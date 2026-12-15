// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

import {console2 as console} from "forge-std/Test.sol";
import {ExchangeBase} from "./ExchangeBase.sol";

import {Order, Side, SignatureType} from "exchange/libraries/OrderStructs.sol";
import {ITradingEE} from "exchange/interfaces/ITrading.sol";
import {ISignaturesEE} from "exchange/interfaces/ISignatures.sol";

/// @notice 一个"能签名、能付款,但收到 1155 头寸时可以选择拒收"的合约钱包。
///         用 POLY_1271 签名类型下单(ed5c770 支持)。trap=true 时 onERC1155Received 直接 revert。
contract TrapWallet {
    bool public trap;

    function setTrap(bool t) external {
        trap = t;
    }

    // ERC-1271:无条件认可任何签名(只为复现,真实钱包不会这样)
    function isValidSignature(bytes32, bytes calldata) external pure returns (bytes4) {
        return 0x1626ba7e;
    }

    function approveToken(address token, address spender) external {
        (bool ok,) = token.call(abi.encodeWithSignature("approve(address,uint256)", spender, type(uint256).max));
        require(ok);
    }

    function onERC1155Received(address, address, uint256, uint256, bytes calldata) external view returns (bytes4) {
        require(!trap, "trap: refuse ERC1155");
        return 0xf23a6e61;
    }

    function onERC1155BatchReceived(address, address, uint256[] calldata, uint256[] calldata, bytes calldata)
        external
        view
        returns (bytes4)
    {
        require(!trap, "trap: refuse ERC1155");
        return 0xbc197c81;
    }
}

/// @title 安全史实验:把公开披露的 CTFExchange 问题在真实合约(ed5c770)上复现
/// @notice 对应文档《09 合约安全:已披露的漏洞与事故》。
///         "鬼成交"(ghost fill):链下撮合已确认,链上 matchOrders 却整笔回滚。
///         两侧资金都没动,只有 operator 白付 gas。
contract SecurityHistoryTest is ExchangeBase {
    /// alice 买 100 A 出 40 USDC,bob 卖 100 A 最低 30 USDC。bob 当 taker,alice 当 maker。
    function _prep() internal returns (Order memory aliceBuy, Order memory bobSell) {
        _giveUSDC(alice, 40 * U);
        _giveTokens(bob, tokenA, 100 * U);
        aliceBuy = _buy(ALICE_PK, tokenA, 40 * U, 100 * U, 0);
        bobSell = _sell(BOB_PK, tokenA, 100 * U, 30 * U, 0);
    }

    function _assertNothingMoved() internal view {
        assertEq(usdc.balanceOf(alice), 40 * U, unicode"alice USDC 没动");
        assertEq(ctf.balanceOf(alice, tokenA), 0, unicode"alice 没拿到头寸");
        assertEq(ctf.balanceOf(bob, tokenA), 100 * U, unicode"bob 头寸没动");
        _assertExchangeEmpty();
    }

    // ---------- 向量 1:Nonce Bump(V1 独有,V2 已移除 nonce) ----------
    // 对手在链下已成交之后、链上结算之前,自己调 incrementNonce,让订单里签的 nonce 过期。
    function test_ghost_nonceBump() public {
        (Order memory aliceBuy, Order memory bobSell) = _prep();
        // 此刻链下撮合引擎已经告诉双方"成交了"。alice 看到行情对她不利,抢在 operator 之前:
        vm.prank(alice);
        exchange.incrementNonce(); // 零成本、任何人都能调用自己的 nonce
        vm.expectRevert(ITradingEE.InvalidNonce.selector);
        _match(bobSell, aliceBuy, 100 * U, 40 * U);
        _assertNothingMoved();
        console.log(unicode"[鬼成交·NonceBump] incrementNonce 之后 matchOrders => InvalidNonce,资金未动");
    }

    // ---------- 向量 2:Allowance Revoke ----------
    function test_ghost_allowanceRevoke() public {
        (Order memory aliceBuy, Order memory bobSell) = _prep();
        vm.prank(alice);
        usdc.approve(address(exchange), 0); // 撤销授权,随时可以再授回来
        vm.expectRevert(); // 来自 USDC 的 transferFrom 授权不足
        _match(bobSell, aliceBuy, 100 * U, 40 * U);
        _assertNothingMoved();
        console.log(unicode"[鬼成交·AllowanceRevoke] 授权清零之后 matchOrders 回滚,资金未动");
        // 对照:把授权授回来,同一笔撮合成功,说明上面的回滚确实是授权不足造成的
        vm.prank(alice);
        usdc.approve(address(exchange), type(uint256).max);
        _match(bobSell, aliceBuy, 100 * U, 40 * U);
        assertEq(ctf.balanceOf(alice, tokenA), 100 * U);
    }

    // ---------- 向量 3:Balance Drain ----------
    function test_ghost_balanceDrain() public {
        (Order memory aliceBuy, Order memory bobSell) = _prep();
        vm.prank(alice);
        address elsewhere = makeAddr("elsewhere");
        usdc.transfer(elsewhere, 40 * U); // 把钱挪走
        vm.expectRevert();
        _match(bobSell, aliceBuy, 100 * U, 40 * U);
        assertEq(ctf.balanceOf(bob, tokenA), 100 * U, unicode"bob 头寸没动");
        _assertExchangeEmpty();
        // 对照:钱回来了,同一笔撮合成功
        vm.prank(elsewhere);
        usdc.transfer(alice, 40 * U);
        _match(bobSell, aliceBuy, 100 * U, 40 * U);
        assertEq(ctf.balanceOf(alice, tokenA), 100 * U);
        console.log(unicode"[鬼成交·BalanceDrain] 余额不足 matchOrders 回滚,头寸未动");
    }

    // ---------- 向量 4:Proxy Trap(ERC1155 收货回调拒收) ----------
    // 同一个合约钱包:trap=false 时能成交,trap=true 时整笔回滚。签名与资金完全一样,只差"收货时翻脸"。
    function test_ghost_receiverTrap() public {
        TrapWallet w = new TrapWallet();
        usdc.mint(address(w), 40 * U);
        w.approveToken(address(usdc), address(exchange));
        _giveTokens(bob, tokenA, 100 * U);

        Order memory wBuy = _mkOrder(address(w), tokenA, Side.BUY, 40 * U, 100 * U);
        wBuy.signatureType = SignatureType.POLY_1271;
        wBuy.signature = hex"01"; // TrapWallet 不看签名内容
        Order memory bobSell = _sell(BOB_PK, tokenA, 100 * U, 30 * U, 0);

        w.setTrap(true);
        vm.expectRevert(); // CTF 把代币转给 w 时回调 onERC1155Received,w 拒收
        _match(bobSell, wBuy, 100 * U, 40 * U);
        assertEq(ctf.balanceOf(bob, tokenA), 100 * U, unicode"bob 头寸没动");
        assertEq(usdc.balanceOf(address(w)), 40 * U, unicode"trap 钱包的钱也没动");
        console.log(unicode"[鬼成交·ProxyTrap] 对手钱包拒收头寸 => 整笔回滚");

        w.setTrap(false); // 对照:同一个钱包,不拒收就能成交
        _match(bobSell, wBuy, 100 * U, 40 * U);
        assertEq(ctf.balanceOf(address(w), tokenA), 100 * U, unicode"不拒收就能成交");
        console.log(unicode"  对照:trap=false 同一笔订单成交成功");
    }

    // ---------- ChainSecurity 已修复项 ----------
    // High:费率没进哈希 => operator 可以把 feeRateBps 改到上限。现在费率在哈希里,偷改就验签失败。
    function test_cs_feeRateIsHashed() public {
        (Order memory aliceBuy, Order memory bobSell) = _prep();
        aliceBuy.feeRateBps = 1000; // 签名后偷改成 10%(MAX_FEE_RATE_BIPS)
        vm.expectRevert(ISignaturesEE.InvalidSignature.selector);
        _match(bobSell, aliceBuy, 100 * U, 40 * U);
        console.log(unicode"[ChainSecurity High] 签名后改 feeRateBps => InvalidSignature");
    }

    // Medium:零地址 signer + 垃圾签名曾被判有效(SilentECDSA.recover 出错返回 0)。现在非法签名直接回滚。
    function test_cs_zeroAddressSigner() public {
        (, Order memory bobSell) = _prep();
        Order memory o = _mkOrder(address(0), tokenA, Side.BUY, 40 * U, 100 * U);
        o.signer = address(0);
        o.signature = abi.encodePacked(bytes32(uint256(1)), bytes32(uint256(2)), uint8(5)); // 非法 v
        vm.expectRevert(bytes("ECDSA: invalid signature")); // 现在由 OpenZeppelin ECDSA 显式 revert
        _match(bobSell, o, 100 * U, 40 * U);
        console.log(unicode"[ChainSecurity Medium] 零地址 signer + 垃圾签名 => 回滚");
    }

    // Low(Risk Accepted):误转进 Exchange 的代币,会被下一个 taker 订单的"盈余"吞掉。
    function test_cs_accidentalTransferGoesToNextTaker() public {
        (Order memory aliceBuy, Order memory bobSell) = _prep();
        // 有人手滑,把 10 份 A 直接转给了 Exchange(用 minter 手里多出来的那份)
        _giveTokens(carol(), tokenA, 10 * U);
        vm.prank(carol());
        ctf.safeTransferFrom(carol(), address(exchange), tokenA, 10 * U, "");
        assertEq(ctf.balanceOf(address(exchange), tokenA), 10 * U);

        // alice 当 taker 买 100 A(maker 是 bob 的卖单),她会连"盈余"一起收下
        _match(aliceBuy, bobSell, 40 * U, 100 * U);
        assertEq(ctf.balanceOf(alice, tokenA), 110 * U, unicode"taker 多得了误转的 10 份");
        _assertExchangeEmpty();
        console.log(unicode"[ChainSecurity Low·RiskAccepted] 误转 10 份被下一个 taker 吞掉:alice 收到 110");
    }

    function carol() internal returns (address) {
        return makeAddr("carol");
    }
}
