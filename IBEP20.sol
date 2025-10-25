// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title IBEP20
 * @dev BEP20 代币标准接口
 */
interface IBEP20 {
    /**
     * @dev 返回代币总供应量
     */
    function totalSupply() external view returns (uint256);

    /**
     * @dev 返回代币小数位数
     */
    function decimals() external view returns (uint8);

    /**
     * @dev 返回代币符号
     */
    function symbol() external view returns (string memory);

    /**
     * @dev 返回代币名称
     */
    function name() external view returns (string memory);

    /**
     * @dev 返回代币所有者
     */
    function getOwner() external view returns (address);

    /**
     * @dev 返回账户余额
     */
    function balanceOf(address account) external view returns (uint256);

    /**
     * @dev 转账代币
     */
    function transfer(address recipient, uint256 amount) external returns (bool);

    /**
     * @dev 返回授权额度
     */
    function allowance(address owner, address spender) external view returns (uint256);

    /**
     * @dev 授权代币
     */
    function approve(address spender, uint256 amount) external returns (bool);

    /**
     * @dev 从授权额度中转账
     */
    function transferFrom(address sender, address recipient, uint256 amount) external returns (bool);

    /**
     * @dev 转账事件
     */
    event Transfer(address indexed from, address indexed to, uint256 value);

    /**
     * @dev 授权事件
     */
    event Approval(address indexed owner, address indexed spender, uint256 value);
}

