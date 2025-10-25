// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "./IBEP20.sol";
import "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/**
 * @title BEP200Manager
 * @dev BEP-200 支付通道管理合约
 * @notice 该合约实现了基于支付通道的链下扩容方案
 */
contract BEP200Manager is ReentrancyGuard {
    using ECDSA for bytes32;

    // 通道状态枚举
    enum ChannelState {
        NonExistent,    // 不存在
        Open,           // 开启
        Challenging,    // 挑战中
        Closed          // 已关闭
    }

    // 通道结构体
    struct Channel {
        address party1;         // 参与者1
        address party2;         // 参与者2
        address token;          // BEP-20代币地址
        uint256 balance1;       // party1的余额
        uint256 balance2;       // party2的余额
        uint256 nonce;          // 当前nonce
        uint256 challengeTime;  // 挑战期结束时间
        ChannelState state;     // 通道状态
    }

    // 争议期时长（24小时）
    uint256 public constant CHALLENGE_PERIOD = 24 hours;

    // 通道ID => 通道信息
    mapping(bytes32 => Channel) public channels;

    // 事件
    event ChannelOpened(
        bytes32 indexed channelId,
        address indexed party1,
        address indexed party2,
        address token,
        uint256 amount1,
        uint256 amount2
    );

    event ChannelJoined(
        bytes32 indexed channelId,
        address indexed party2,
        uint256 amount2
    );

    event ChannelCooperativelyClosed(
        bytes32 indexed channelId,
        uint256 finalBalance1,
        uint256 finalBalance2
    );

    event ChannelUnilaterallyClosed(
        bytes32 indexed channelId,
        address indexed initiator,
        uint256 nonce,
        uint256 balance1
    );

    event ChannelChallenged(
        bytes32 indexed channelId,
        address indexed challenger,
        uint256 nonce,
        uint256 balance1
    );

    event ChannelSettled(
        bytes32 indexed channelId,
        uint256 finalBalance1,
        uint256 finalBalance2
    );

    /**
     * @dev 生成通道ID
     */
    function getChannelId(
        address party1,
        address party2,
        address token
    ) public pure returns (bytes32) {
        require(party1 != party2, "Parties must be different");
        require(party1 != address(0) && party2 != address(0), "Invalid party address");
        require(token != address(0), "Invalid token address");
        
        // 确保通道ID唯一性，使用排序后的地址
        if (party1 < party2) {
            return keccak256(abi.encodePacked(party1, party2, token));
        } else {
            return keccak256(abi.encodePacked(party2, party1, token));
        }
    }

    /**
     * @dev 开启通道（由party1发起）
     */
    function openChannel(
        address party2,
        address token,
        uint256 amount
    ) external nonReentrant {
        require(amount > 0, "Amount must be greater than 0");
        
        bytes32 channelId = getChannelId(msg.sender, party2, token);
        require(channels[channelId].state == ChannelState.NonExistent, "Channel already exists");

        // 转入代币
        require(
            IBEP20(token).transferFrom(msg.sender, address(this), amount),
            "Token transfer failed"
        );

        // 创建通道
        channels[channelId] = Channel({
            party1: msg.sender,
            party2: party2,
            token: token,
            balance1: amount,
            balance2: 0,
            nonce: 0,
            challengeTime: 0,
            state: ChannelState.Open
        });

        emit ChannelOpened(channelId, msg.sender, party2, token, amount, 0);
    }

    /**
     * @dev 加入通道（由party2加入）
     */
    function joinChannel(
        address party1,
        address token,
        uint256 amount
    ) external nonReentrant {
        require(amount > 0, "Amount must be greater than 0");
        
        bytes32 channelId = getChannelId(party1, msg.sender, token);
        Channel storage channel = channels[channelId];
        
        require(channel.state == ChannelState.Open, "Channel not open");
        require(channel.balance2 == 0, "Already joined");
        require(
            channel.party2 == msg.sender || channel.party1 == msg.sender,
            "Not a party of this channel"
        );

        // 转入代币
        require(
            IBEP20(token).transferFrom(msg.sender, address(this), amount),
            "Token transfer failed"
        );

        channel.balance2 = amount;

        emit ChannelJoined(channelId, msg.sender, amount);
    }

    /**
     * @dev 合作关闭通道
     */
    function cooperativeClose(
        bytes32 channelId,
        uint256 finalBalance1,
        uint256 finalBalance2,
        bytes memory signature1,
        bytes memory signature2
    ) external nonReentrant {
        Channel storage channel = channels[channelId];
        require(channel.state == ChannelState.Open, "Channel not open");
        require(
            msg.sender == channel.party1 || msg.sender == channel.party2,
            "Not a participant"
        );

        // 验证余额总和
        uint256 totalBalance = channel.balance1 + channel.balance2;
        require(
            finalBalance1 + finalBalance2 == totalBalance,
            "Invalid final balances"
        );

        // 构造消息哈希
        bytes32 messageHash = keccak256(
            abi.encodePacked(
                "COOPERATIVE_CLOSE",
                channelId,
                finalBalance1,
                finalBalance2
            )
        );
        bytes32 ethSignedMessageHash = MessageHashUtils.toEthSignedMessageHash(messageHash);

        // 验证签名
        address signer1 = ECDSA.recover(ethSignedMessageHash, signature1);
        address signer2 = ECDSA.recover(ethSignedMessageHash, signature2);

        require(
            (signer1 == channel.party1 && signer2 == channel.party2) ||
            (signer1 == channel.party2 && signer2 == channel.party1),
            "Invalid signatures"
        );

        // 关闭通道并转账
        channel.state = ChannelState.Closed;
        _transferFunds(channel, finalBalance1, finalBalance2);

        emit ChannelCooperativelyClosed(channelId, finalBalance1, finalBalance2);
    }

    /**
     * @dev 单方面关闭通道
     */
    function unilateralClose(
        bytes32 channelId,
        uint256 nonce,
        uint256 balance1,
        bytes memory signature
    ) external nonReentrant {
        Channel storage channel = channels[channelId];
        require(channel.state == ChannelState.Open, "Channel not open");
        require(
            msg.sender == channel.party1 || msg.sender == channel.party2,
            "Not a participant"
        );
        require(nonce > channel.nonce, "Nonce must be greater");

        uint256 totalBalance = channel.balance1 + channel.balance2;
        uint256 balance2 = totalBalance - balance1;
        require(balance1 <= totalBalance, "Invalid balance");

        // 构造消息哈希
        bytes32 messageHash = keccak256(
            abi.encodePacked(
                "STATE_UPDATE",
                channelId,
                nonce,
                balance1,
                balance2
            )
        );
        bytes32 ethSignedMessageHash = MessageHashUtils.toEthSignedMessageHash(messageHash);

        // 验证对方签名
        address otherParty = (msg.sender == channel.party1) ? channel.party2 : channel.party1;
        address signer = ECDSA.recover(ethSignedMessageHash, signature);
        require(signer == otherParty, "Invalid signature");

        // 更新通道状态
        channel.nonce = nonce;
        channel.balance1 = balance1;
        channel.balance2 = balance2;
        channel.challengeTime = block.timestamp + CHALLENGE_PERIOD;
        channel.state = ChannelState.Challenging;

        emit ChannelUnilaterallyClosed(channelId, msg.sender, nonce, balance1);
    }

    /**
     * @dev 挑战单方面关闭
     */
    function challenge(
        bytes32 channelId,
        uint256 nonce,
        uint256 balance1,
        bytes memory signature
    ) external nonReentrant {
        Channel storage channel = channels[channelId];
        require(channel.state == ChannelState.Challenging, "Not in challenge period");
        require(
            msg.sender == channel.party1 || msg.sender == channel.party2,
            "Not a participant"
        );
        require(nonce > channel.nonce, "Nonce must be greater");
        require(block.timestamp < channel.challengeTime, "Challenge period expired");

        uint256 totalBalance = channel.balance1 + channel.balance2;
        uint256 balance2 = totalBalance - balance1;
        require(balance1 <= totalBalance, "Invalid balance");

        // 构造消息哈希
        bytes32 messageHash = keccak256(
            abi.encodePacked(
                "STATE_UPDATE",
                channelId,
                nonce,
                balance1,
                balance2
            )
        );
        bytes32 ethSignedMessageHash = MessageHashUtils.toEthSignedMessageHash(messageHash);

        // 验证对方签名
        address otherParty = (msg.sender == channel.party1) ? channel.party2 : channel.party1;
        address signer = ECDSA.recover(ethSignedMessageHash, signature);
        require(signer == otherParty, "Invalid signature");

        // 更新状态
        channel.nonce = nonce;
        channel.balance1 = balance1;
        channel.balance2 = balance2;

        emit ChannelChallenged(channelId, msg.sender, nonce, balance1);
    }

    /**
     * @dev 结算通道
     */
    function settle(bytes32 channelId) external nonReentrant {
        Channel storage channel = channels[channelId];
        require(channel.state == ChannelState.Challenging, "Not in challenge period");
        require(block.timestamp >= channel.challengeTime, "Challenge period not expired");

        // 关闭通道并转账
        channel.state = ChannelState.Closed;
        _transferFunds(channel, channel.balance1, channel.balance2);

        emit ChannelSettled(channelId, channel.balance1, channel.balance2);
    }

    /**
     * @dev 内部函数：转账
     */
    function _transferFunds(
        Channel storage channel,
        uint256 amount1,
        uint256 amount2
    ) internal {
        if (amount1 > 0) {
            require(
                IBEP20(channel.token).transfer(channel.party1, amount1),
                "Transfer to party1 failed"
            );
        }
        if (amount2 > 0) {
            require(
                IBEP20(channel.token).transfer(channel.party2, amount2),
                "Transfer to party2 failed"
            );
        }
    }

    /**
     * @dev 查询通道信息
     */
    function getChannel(bytes32 channelId) external view returns (
        address party1,
        address party2,
        address token,
        uint256 balance1,
        uint256 balance2,
        uint256 nonce,
        uint256 challengeTime,
        ChannelState state
    ) {
        Channel storage channel = channels[channelId];
        return (
            channel.party1,
            channel.party2,
            channel.token,
            channel.balance1,
            channel.balance2,
            channel.nonce,
            channel.challengeTime,
            channel.state
        );
    }
}

