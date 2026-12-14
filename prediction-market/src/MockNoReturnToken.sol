// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

/// @title MockNoReturnToken
/// @notice USDT 风格的 ERC20:transfer / transferFrom **不返回 bool**(approve 照常)。仅用于测试。
/// @dev 0.5.x 的 Gnosis CTF 用 `require(token.transferFrom(...))`,对这种代币会因返回数据长度为 0 而 revert。
contract MockNoReturnToken {
    string public constant name = "Mock USDT-like";
    string public constant symbol = "mUSDT";
    uint8 public constant decimals = 6;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    // 注意:没有 returns (bool)
    function transfer(address to, uint256 amount) external {
        require(balanceOf[msg.sender] >= amount, "balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
    }

    function transferFrom(address from, address to, uint256 amount) external {
        uint256 a = allowance[from][msg.sender];
        require(a >= amount && balanceOf[from] >= amount, "allowance/balance");
        if (a != type(uint256).max) allowance[from][msg.sender] = a - amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
    }
}
