// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

import {console2 as console} from "forge-std/Test.sol";
import {ExchangeBase} from "./ExchangeBase.sol";

import {Order, Side, SignatureType, OrderStatus, ORDER_TYPEHASH} from "exchange/libraries/OrderStructs.sol";
import {CalculatorHelper} from "exchange/libraries/CalculatorHelper.sol";
import {PolyProxyLib} from "exchange/libraries/PolyProxyLib.sol";
import {PolySafeLib} from "exchange/libraries/PolySafeLib.sol";
import {ITradingEE} from "exchange/interfaces/ITrading.sol";
import {IAuthEE} from "exchange/interfaces/IAuth.sol";
import {IFeesEE} from "exchange/interfaces/IFees.sol";
import {ISignaturesEE} from "exchange/interfaces/ISignatures.sol";
import {IRegistryEE} from "exchange/interfaces/IRegistry.sol";

/// @title 实验 2:真实 ctf-exchange(Polymarket CTFExchange @ ed5c770,solc 0.8.15)
/// @notice 对应手册《04 CTFExchange 原理与架构》§4 的带数字例子。
///         价格约定:价格 = 付出 / 得到(买单)或 得到 / 付出(卖单),USDC 与份额都是 6 位小数。
contract ExchangeTest is ExchangeBase {
    // 手册 04 §4.6 eip712_order.py 的输出(Python 验算值)
    address constant PY_EXCHANGE = 0x4bFb41d5B3570DeFd03C39a9A4D8dE6Bd8B8982E; // Polygon 主网 Exchange 地址
    bytes32 constant PY_DS_137 = 0x1a573e3617c78403b5b4b892827992f027b03d4eaf570048b8ee8cdd84d151be;
    bytes32 constant PY_ORDER_TYPEHASH = 0xa852566c4e14d00869b6db0220888a9090a13eccdaea03713ff0a3d27bf9767c;
    bytes32 constant PY_STRUCT_HASH = 0xffca6035f86aac6a6cd1baafcea3171071970bc0acf146030bd8e6d8466ec92a;
    bytes32 constant PY_ORDER_HASH = 0x1b7bba065290368b9c111ec3ba3b7848182cca722ed3f17a14309032f77127e5;
    bytes32 constant PY_R = 0xab9e519683554e6d3cdc8e7ef260d565657268593700fd64ce3c17f64e301a0f;
    bytes32 constant PY_S = 0x6c4fc08b112497856b60ab5f4d1698a238ac3ba7415750238ec0ff4878f8c9bd;
    bytes32 constant PY_ORDER_HASH_BSC = 0xd15398cc3aba0fa5ff4c409b51a3d5493ebcf7b98cd7e13b5b0d621274ec4d32;
    address constant PY_MAKER = 0x0376AAc07Ad725E01357B1725B5ceC61aE10473c;

    // =====================================================================
    // 0) EIP-712:domain separator 与 order hash
    // =====================================================================
    function _domainSep(string memory name, string memory ver, uint256 chainId, address verifying)
        internal
        pure
        returns (bytes32)
    {
        return keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256(bytes(name)),
                keccak256(bytes(ver)),
                chainId,
                verifying
            )
        );
    }

    function _structHash(Order memory o) internal pure returns (bytes32) {
        return keccak256(
            abi.encode(
                ORDER_TYPEHASH, o.salt, o.maker, o.signer, o.taker, o.tokenId, o.makerAmount, o.takerAmount,
                o.expiration, o.nonce, o.feeRateBps, o.side, o.signatureType
            )
        );
    }

    // 手册里那张示例订单(maker=signer=vm.addr(0xB0B),买 100 份 @0.50)
    function _manualOrder() internal pure returns (Order memory o) {
        o = Order({
            salt: 1234567890,
            maker: PY_MAKER,
            signer: PY_MAKER,
            taker: address(0),
            tokenId: uint256(keccak256("demo-YES-token")),
            makerAmount: 50_000_000,
            takerAmount: 100_000_000,
            expiration: 0,
            nonce: 0,
            feeRateBps: 0,
            side: Side.BUY,
            signatureType: SignatureType.EOA,
            signature: ""
        });
    }

    /// 用手册的输入(chainId=137,Polygon 主网 Exchange 地址)纯计算,与 Python 逐项对拍;
    /// 并检查 vm.sign(0xB0B, orderHash) 与手册里 Python 的确定性签名(RFC 6979)是否逐字节相同
    function test_eip712_matchesManualPython() public view {
        assertEq(vm.addr(BOB_PK), PY_MAKER, unicode"0xB0B 派生地址 = 手册 maker");
        assertEq(ORDER_TYPEHASH, PY_ORDER_TYPEHASH, "ORDER_TYPEHASH");

        bytes32 ds = _domainSep("Polymarket CTF Exchange", "1", 137, PY_EXCHANGE);
        Order memory o = _manualOrder();
        bytes32 sh = _structHash(o);
        bytes32 oh = keccak256(abi.encodePacked("\x19\x01", ds, sh));

        console.log(unicode"== 手册输入: chainId=137, verifyingContract=0x4bFb...982E ==");
        console.log("domainSeparator:");
        console.logBytes32(ds);
        console.log("ORDER_TYPEHASH:");
        console.logBytes32(ORDER_TYPEHASH);
        console.log("structHash:");
        console.logBytes32(sh);
        console.log("orderHash:");
        console.logBytes32(oh);
        assertEq(ds, PY_DS_137, "domainSeparator");
        assertEq(sh, PY_STRUCT_HASH, "structHash");
        assertEq(oh, PY_ORDER_HASH, "orderHash");

        // 手册里 Python 给出的签名(r,s,v=27):直接在 EVM 里 ecrecover,必须还原出 maker
        assertEq(ecrecover(oh, 27, PY_R, PY_S), PY_MAKER, unicode"手册 Python 的签名,链上 ecrecover 能还原出 maker");
        // Foundry 的 vm.sign 对同一 hash 给出的签名:同样能还原出 maker,但 (r,s) 与 Python 的不是逐字节相同——
        // 两边选的随机数 k 不同(ECDSA 合法签名不唯一),这不是不一致,只说明"签名字节"不能当作 hash 的指纹。
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(BOB_PK, oh);
        console.log(unicode"vm.sign 签名 r:");
        console.logBytes32(r);
        console.log("s:");
        console.logBytes32(s);
        console.log("v:", v);
        console.log(unicode"手册 Python 签名 r:");
        console.logBytes32(PY_R);
        assertEq(ecrecover(oh, v, r, s), PY_MAKER, unicode"vm.sign 签名 ecrecover");
        assertTrue(r != PY_R, unicode"两个实现的 k 不同,签名字节不同");

        // 换一条链(chainId=56)同一订单 hash 完全不同:签名不能跨链重放
        bytes32 ohBsc = keccak256(abi.encodePacked("\x19\x01", _domainSep("Polymarket CTF Exchange", "1", 56, PY_EXCHANGE), sh));
        console.log(unicode"chainId=56 的 orderHash:");
        console.logBytes32(ohBsc);
        assertEq(ohBsc, PY_ORDER_HASH_BSC);
    }

    /// 真合约:本地 chainId=31337 与新部署的 exchange 地址下的 domain separator / order hash
    function test_eip712_realContract() public view {
        Order memory o = _manualOrder();
        bytes32 expectedDs = _domainSep("Polymarket CTF Exchange", "1", block.chainid, address(exchange));
        bytes32 expectedHash = keccak256(abi.encodePacked("\x19\x01", expectedDs, _structHash(o)));

        console.log(unicode"本地测试链 chainId:", block.chainid);
        console.log(unicode"exchange 地址:", address(exchange));
        console.log("exchange.domainSeparator():");
        console.logBytes32(exchange.domainSeparator());
        console.log(unicode"exchange.hashOrder(手册订单):");
        console.logBytes32(exchange.hashOrder(o));

        assertEq(exchange.domainSeparator(), expectedDs, unicode"合约的 domainSeparator = EIP-712 公式");
        assertEq(exchange.hashOrder(o), expectedHash, unicode"合约的 hashOrder = EIP-712 公式");
        assertTrue(exchange.hashOrder(o) != PY_ORDER_HASH, unicode"链/地址不同 => hash 不同(防跨域重放)");
    }

    // =====================================================================
    // 1) NORMAL(买 vs 卖,COMPLEMENTARY)
    // =====================================================================
    /// alice 挂买单:愿以 0.40 买 100 份 A(付 40 USDC)。bob 主动卖:100 份 A,最低 0.30(30 USDC)。
    /// 撮合按挂单方(maker)的价 0.40 成交,bob 多得的 10 USDC 就是"价格改善"。
    function test_normal_buyVsSell() public {
        _giveUSDC(alice, 40 * U);
        _giveTokens(bob, tokenA, 100 * U);
        uint256 total0 = _usdcTotal();
        _logAll(unicode"[NORMAL 前]");

        Order memory aliceBuy = _buy(ALICE_PK, tokenA, 40 * U, 100 * U, 0); // 0.40
        Order memory bobSell = _sell(BOB_PK, tokenA, 100 * U, 30 * U, 0); // 最低 0.30
        console.log(unicode"alice 买价(1e18 缩放):", CalculatorHelper.calculatePrice(aliceBuy));
        console.log(unicode"bob   卖价(1e18 缩放):", CalculatorHelper.calculatePrice(bobSell));

        // matchOrders(taker=bob 的卖单, [alice 的买单], takerFillAmount=bob 付出 100 A, makerFillAmounts=[alice 付出 40 USDC])
        _match(bobSell, aliceBuy, 100 * U, 40 * U);
        _logAll(unicode"[NORMAL 后]");

        assertEq(usdc.balanceOf(alice), 0, unicode"alice 付 40 USDC");
        assertEq(ctf.balanceOf(alice, tokenA), 100 * U, unicode"alice 得 100 A");
        assertEq(usdc.balanceOf(bob), 40 * U, unicode"bob 得 40 USDC(要价 30,多得 10 = 价格改善)");
        assertEq(ctf.balanceOf(bob, tokenA), 0);
        assertEq(_usdcTotal(), total0, unicode"抵押品守恒");
        assertEq(usdc.balanceOf(address(ctf)), 100 * U, unicode"CTF 里的抵押不变(只是 minter 造头寸时放进去的 100)");
        _assertExchangeEmpty();
    }

    // =====================================================================
    // 2) MINT(两个买单,互补代币 => split)
    // =====================================================================
    // alice 买 100 A @0.60(60 USDC),bob 买 100 A' @0.40(40 USDC)。0.60+0.40=1,交叉。
    /// Exchange 拿 100 USDC 去 CTF split 出 100 A + 100 A',分别发给两人。
    function test_mint() public {
        _giveUSDC(alice, 60 * U);
        _giveUSDC(bob, 40 * U);
        uint256 total0 = _usdcTotal();
        uint256 ctf0 = usdc.balanceOf(address(ctf));
        _logAll(unicode"[MINT 前]");

        Order memory aliceBuyA = _buy(ALICE_PK, tokenA, 60 * U, 100 * U, 0);
        Order memory bobBuyB = _buy(BOB_PK, tokenB, 40 * U, 100 * U, 0);
        _match(bobBuyB, aliceBuyA, 40 * U, 60 * U);
        _logAll(unicode"[MINT 后]");

        assertEq(usdc.balanceOf(alice), 0);
        assertEq(usdc.balanceOf(bob), 0);
        assertEq(ctf.balanceOf(alice, tokenA), 100 * U, unicode"alice 得 100 A");
        assertEq(ctf.balanceOf(bob, tokenB), 100 * U, unicode"bob 得 100 A'");
        assertEq(usdc.balanceOf(address(ctf)) - ctf0, 100 * U, unicode"100 USDC 被锁进 CTF 支撑新铸的 100 对");
        assertEq(_usdcTotal(), total0, unicode"抵押品守恒");
        _assertExchangeEmpty();
    }

    /// MINT 价格改善:bob(taker)愿付 0.65(65 USDC 买 100 A'),alice 挂 0.40。合计 105,只需 100 去 split,
    /// 多出的 5 USDC 退还 taker bob(手册 §4.3 价格改善版)。
    function test_mint_priceImprovementRefund() public {
        _giveUSDC(alice, 40 * U);
        _giveUSDC(bob, 65 * U);
        Order memory aliceBuyA = _buy(ALICE_PK, tokenA, 40 * U, 100 * U, 0); // 0.40
        Order memory bobBuyB = _buy(BOB_PK, tokenB, 65 * U, 100 * U, 0); // 0.65
        _match(bobBuyB, aliceBuyA, 65 * U, 40 * U);
        _logAll(unicode"[MINT 价格改善 后]");

        assertEq(ctf.balanceOf(alice, tokenA), 100 * U);
        assertEq(ctf.balanceOf(bob, tokenB), 100 * U);
        assertEq(usdc.balanceOf(alice), 0, unicode"alice 付 40");
        assertEq(usdc.balanceOf(bob), 5 * U, unicode"bob 拉进 65,退回 5,实付 60");
        _assertExchangeEmpty();
    }

    // =====================================================================
    // 3) MERGE(两个卖单,互补代币 => merge)
    // =====================================================================
    // alice 卖 100 A @0.40(要 40 USDC),bob 卖 100 A' 最低 @0.50(要 50 USDC)。0.40+0.50<=1,交叉。
    /// Exchange 把 100 A + 100 A' merge 回 100 USDC:alice 得 40(她的挂价),bob 得剩下的 60(要价 50,多 10 = 价格改善)。
    function test_merge() public {
        _giveTokens(alice, tokenA, 100 * U);
        _giveTokens(bob, tokenB, 100 * U);
        uint256 total0 = _usdcTotal();
        uint256 ctf0 = usdc.balanceOf(address(ctf));
        _logAll(unicode"[MERGE 前]");

        Order memory aliceSellA = _sell(ALICE_PK, tokenA, 100 * U, 40 * U, 0);
        Order memory bobSellB = _sell(BOB_PK, tokenB, 100 * U, 50 * U, 0);
        _match(bobSellB, aliceSellA, 100 * U, 100 * U);
        _logAll(unicode"[MERGE 后]");

        assertEq(usdc.balanceOf(alice), 40 * U);
        assertEq(usdc.balanceOf(bob), 60 * U);
        assertEq(ctf.balanceOf(alice, tokenA), 0);
        assertEq(ctf.balanceOf(bob, tokenB), 0);
        assertEq(ctf0 - usdc.balanceOf(address(ctf)), 100 * U, unicode"100 USDC 从 CTF 释放出来");
        assertEq(_usdcTotal(), total0, unicode"抵押品守恒");
        _assertExchangeEmpty();
    }

    // =====================================================================
    // 4) 手续费
    // =====================================================================
    // 手册 §4.5 + 手册 04 (06b) 里的 "买 100 份 @0.40、200bps => 2 个代币"
    function test_fee_normal_200bps() public {
        _giveUSDC(alice, 40 * U);
        _giveTokens(bob, tokenA, 100 * U);
        uint256 total0 = _usdcTotal();

        Order memory aliceBuy = _buy(ALICE_PK, tokenA, 40 * U, 100 * U, 200); // 0.40,签名费率 200 bps
        Order memory bobSell = _sell(BOB_PK, tokenA, 100 * U, 30 * U, 200);
        _match(bobSell, aliceBuy, 100 * U, 40 * U);
        _logAll(unicode"[NORMAL + 200bps 费 后]");

        // 买单(alice):费用从"收到的份额"里扣 = 200bps * min(0.4,0.6) * (100/0.4)... => 2 份
        assertEq(ctf.balanceOf(alice, tokenA), 98 * U, unicode"alice 收到 100 - 2 = 98 A");
        assertEq(ctf.balanceOf(operator, tokenA), 2 * U, unicode"operator 收到 2 个 A 的手续费");
        // 卖单(bob):费用从"收到的 USDC"里扣 = 200bps * min(0.4,0.6) * 100 = 0.8 USDC(价格用实际成交价 0.40)
        assertEq(usdc.balanceOf(bob), 40 * U - 0.8e6, unicode"bob 收到 40 - 0.8 = 39.2 USDC");
        assertEq(usdc.balanceOf(operator), 0.8e6, unicode"operator 收到 0.8 USDC 的手续费");
        assertEq(_usdcTotal(), total0);
        _assertExchangeEmpty();
        console.log(unicode"买方费 2.000000 份 A,按成交价 0.40 折合 0.800000 USDC;卖方费 0.800000 USDC => 两侧同价值(对称)");
    }

    // 手册 §4.5 的对称费用表:同一费率 200bps,"买 A @p"与"卖 A' @(1-p)"等价
    function test_fee_symmetryTable() public pure {
        console.log(unicode"== 手续费 baseRate=200bps,100 份 ==");
        _feeRow(unicode"买 100 A  @0.50", 200, 100 * U, 50 * U, 100 * U, Side.BUY, 2 * U);
        _feeRow(unicode"卖 100 A' @0.50", 200, 100 * U, 100 * U, 50 * U, Side.SELL, 1 * U);
        _feeRow(unicode"买 100 A  @0.10", 200, 100 * U, 10 * U, 100 * U, Side.BUY, 2 * U);
        _feeRow(unicode"卖 100 A  @0.90", 200, 100 * U, 100 * U, 90 * U, Side.SELL, 0.2e6);
        _feeRow(unicode"买 100 A  @0.90", 200, 100 * U, 90 * U, 100 * U, Side.BUY, 222222);
        _feeRow(unicode"卖 100 A' @0.10", 200, 100 * U, 100 * U, 10 * U, Side.SELL, 0.2e6);
        _feeRow(unicode"买 100 A  @0.40", 200, 100 * U, 40 * U, 100 * U, Side.BUY, 2 * U);
        // 手册 §七"手续费为什么是 min(p,1-p)"推导表里的另外两个价格(200bps、100 份):
        // 卖 A @0.99 收 0.02 USDC;对称的"买 A' @0.01"收 2 份代币,折合 2 x 0.01 = 0.02 USDC
        _feeRow(unicode"卖 100 A  @0.99", 200, 100 * U, 100 * U, 99 * U, Side.SELL, 0.02e6);
        _feeRow(unicode"买 100 A' @0.01", 200, 100 * U, 1 * U, 100 * U, Side.BUY, 2 * U);
        // 卖 A @0.70 收 0.6 USDC;对称的"买 A' @0.30"收 2 份代币,折合 2 x 0.30 = 0.6 USDC
        _feeRow(unicode"卖 100 A  @0.70", 200, 100 * U, 100 * U, 70 * U, Side.SELL, 0.6e6);
        _feeRow(unicode"买 100 A' @0.30", 200, 100 * U, 30 * U, 100 * U, Side.BUY, 2 * U);
        // 对称性:p=0.9 时 买 A 折合价值 = 222222 * 0.9 ≈ 0.2 USDC = 卖 A 的 0.2 USDC
        assertApproxEqAbs(uint256(222222) * 9 / 10, uint256(200000), 1);
    }

    function _feeRow(string memory name, uint256 bps, uint256 tokens, uint256 mk, uint256 tk, Side side, uint256 expect)
        internal
        pure
    {
        uint256 fee = CalculatorHelper.calculateFee(bps, tokens, mk, tk, side);
        console.log(string.concat(name, unicode"  fee=", _f6(fee), side == Side.BUY ? unicode" 个代币" : " USDC"));
        require(fee == expect, "fee mismatch");
    }

    function _f6(uint256 x) internal pure returns (string memory) {
        bytes memory d = bytes(_toStr(x % 1e6));
        string memory frac = string(d);
        while (bytes(frac).length < 6) frac = string.concat("0", frac);
        return string.concat(_toStr(x / 1e6), ".", frac);
    }

    function _toStr(uint256 v) internal pure returns (string memory) {
        if (v == 0) return "0";
        uint256 n = v;
        uint256 len;
        while (n != 0) {
            len++;
            n /= 10;
        }
        bytes memory b = new bytes(len);
        while (v != 0) {
            b[--len] = bytes1(uint8(48 + (v % 10)));
            v /= 10;
        }
        return string(b);
    }

    function test_revert_feeTooHigh() public {
        _giveUSDC(alice, 40 * U);
        _giveTokens(bob, tokenA, 100 * U);
        Order memory aliceBuy = _buy(ALICE_PK, tokenA, 40 * U, 100 * U, 1001); // 上限 1000 bps = 10%
        Order memory bobSell = _sell(BOB_PK, tokenA, 100 * U, 30 * U, 0);
        vm.expectRevert(IFeesEE.FeeTooHigh.selector);
        _match(bobSell, aliceBuy, 100 * U, 40 * U);
    }

    // =====================================================================
    // 5) 部分成交与 remaining
    // =====================================================================
    function test_partialFills_remaining() public {
        _giveUSDC(alice, 50 * U);
        _giveTokens(bob, tokenA, 140 * U); // 前三笔共 100 A,再多备 40 A 给"想吃 20 USDC"那笔(它会先把 40 A 转进交易所)

        // alice 挂单:50 USDC 买 100 A(0.50)。bob 分三次来吃(每次一张新的卖单)
        Order memory aliceBuy = _buy(ALICE_PK, tokenA, 50 * U, 100 * U, 0);
        bytes32 h = exchange.hashOrder(aliceBuy);

        // 第 1 笔:alice 付出 25 USDC(得 50 A)
        _match(_sell(BOB_PK, tokenA, 50 * U, 25 * U, 0), aliceBuy, 50 * U, 25 * U);
        OrderStatus memory st = exchange.getOrderStatus(h);
        console.log(unicode"第1笔后 alice 买单: filledOrCancelled=%s remaining=%s", st.isFilledOrCancelled, st.remaining);
        assertEq(st.remaining, 25 * U);
        assertFalse(st.isFilledOrCancelled);
        assertEq(ctf.balanceOf(alice, tokenA), 50 * U);

        // 第 2 笔:alice 再付 15 USDC(得 30 A)
        _match(_sell(BOB_PK, tokenA, 30 * U, 15 * U, 0), aliceBuy, 30 * U, 15 * U);
        st = exchange.getOrderStatus(h);
        console.log(unicode"第2笔后 alice 买单: filledOrCancelled=%s remaining=%s", st.isFilledOrCancelled, st.remaining);
        assertEq(st.remaining, 10 * U);
        assertEq(ctf.balanceOf(alice, tokenA), 80 * U);

        // 第 3 笔:想再吃 20 USDC > 剩余 10 => MakingGtRemaining
        Order memory bobSell3 = _sell(BOB_PK, tokenA, 40 * U, 20 * U, 0);
        vm.expectRevert(ITradingEE.MakingGtRemaining.selector);
        _match(bobSell3, aliceBuy, 40 * U, 20 * U);
        console.log(unicode"第3笔想吃 20 USDC > 剩余 10 USDC => revert MakingGtRemaining");

        // 第 3 笔改成刚好吃完 10 USDC(得 20 A)=> 订单被标记 filled
        _match(_sell(BOB_PK, tokenA, 20 * U, 10 * U, 0), aliceBuy, 20 * U, 10 * U);
        st = exchange.getOrderStatus(h);
        console.log(unicode"吃完后: filledOrCancelled=%s remaining=%s", st.isFilledOrCancelled, st.remaining);
        assertTrue(st.isFilledOrCancelled);
        assertEq(st.remaining, 0);
        assertEq(ctf.balanceOf(alice, tokenA), 100 * U);
        assertEq(usdc.balanceOf(bob), 50 * U);
        _assertExchangeEmpty();
    }

    /// taker 自己的单也有 remaining:takerFillAmount 超过它签名的 makerAmount => MakingGtRemaining
    function test_revert_takerOverfill() public {
        _giveUSDC(alice, 200 * U);
        _giveTokens(bob, tokenA, 100 * U);
        Order memory aliceBuy = _buy(ALICE_PK, tokenA, 100 * U, 200 * U, 0);
        Order memory bobSell = _sell(BOB_PK, tokenA, 100 * U, 40 * U, 0);
        vm.expectRevert(ITradingEE.MakingGtRemaining.selector);
        _match(bobSell, aliceBuy, 150 * U, 75 * U); // bob 只签了 100 A
    }

    // =====================================================================
    // 6) 取消 / nonce / 过期
    // =====================================================================
    function test_cancelOrder() public {
        _giveUSDC(alice, 40 * U);
        _giveTokens(bob, tokenA, 100 * U);
        Order memory aliceBuy = _buy(ALICE_PK, tokenA, 40 * U, 100 * U, 0);
        Order memory bobSell = _sell(BOB_PK, tokenA, 100 * U, 30 * U, 0);

        // 非 maker 不能取消
        vm.prank(bob);
        vm.expectRevert(ITradingEE.NotOwner.selector);
        exchange.cancelOrder(aliceBuy);

        vm.prank(alice);
        exchange.cancelOrder(aliceBuy);
        assertTrue(exchange.getOrderStatus(exchange.hashOrder(aliceBuy)).isFilledOrCancelled);
        // 重复取消也不行
        vm.prank(alice);
        vm.expectRevert(ITradingEE.OrderFilledOrCancelled.selector);
        exchange.cancelOrder(aliceBuy);
        // 被取消的单不能再撮合
        vm.expectRevert(ITradingEE.OrderFilledOrCancelled.selector);
        _match(bobSell, aliceBuy, 100 * U, 40 * U);
        console.log(unicode"取消后撮合 => revert OrderFilledOrCancelled");
    }

    /// nonce 是"一键作废这个账户所有旧单"的开关:incrementNonce 后,nonce=0 的订单全部失效
    function test_nonce_incrementInvalidatesOldOrders() public {
        _giveUSDC(alice, 40 * U);
        _giveTokens(bob, tokenA, 100 * U);
        Order memory aliceBuy = _buy(ALICE_PK, tokenA, 40 * U, 100 * U, 0);
        Order memory bobSell = _sell(BOB_PK, tokenA, 100 * U, 30 * U, 0);
        assertEq(exchange.nonces(alice), 0);
        vm.prank(alice);
        exchange.incrementNonce();
        assertEq(exchange.nonces(alice), 1);
        vm.expectRevert(ITradingEE.InvalidNonce.selector);
        _match(bobSell, aliceBuy, 100 * U, 40 * U);
        console.log(unicode"alice.nonce 0 -> 1 之后,nonce=0 的旧单 => revert InvalidNonce");

        // 用新 nonce 重新签的单可以成交
        Order memory fresh = _mkOrder(alice, tokenA, Side.BUY, 40 * U, 100 * U);
        fresh.nonce = 1;
        _sign(ALICE_PK, fresh);
        _match(bobSell, fresh, 100 * U, 40 * U);
        assertEq(ctf.balanceOf(alice, tokenA), 100 * U);
    }

    function test_expiration() public {
        _giveUSDC(alice, 40 * U);
        _giveTokens(bob, tokenA, 100 * U);
        Order memory o = _mkOrder(alice, tokenA, Side.BUY, 40 * U, 100 * U);
        o.expiration = block.timestamp + 1 hours;
        _sign(ALICE_PK, o);
        Order memory bobSell = _sell(BOB_PK, tokenA, 100 * U, 30 * U, 0);

        vm.warp(block.timestamp + 2 hours);
        vm.expectRevert(ITradingEE.OrderExpired.selector);
        _match(bobSell, o, 100 * U, 40 * U);
        console.log(unicode"expiration 已过 => revert OrderExpired");
        // expiration=0 表示永不过期(别的测试里都是 0)
    }

    // =====================================================================
    // 7) 签名类型:EOA / POLY_PROXY / POLY_GNOSIS_SAFE
    // =====================================================================
    function test_signature_polyProxy_derivedWallet() public {
        address proxyImpl = proxyFactory.getImplementation();
        address wallet = exchange.getPolyProxyWalletAddress(alice);
        address viaLib = PolyProxyLib.getProxyWalletAddress(alice, proxyImpl, address(proxyFactory));
        console.log(unicode"== POLY_PROXY ==");
        console.log("signer(EOA)           :", alice);
        console.log("proxyFactory          :", address(proxyFactory));
        console.log("implementation        :", proxyImpl);
        console.log(unicode"CREATE2 推出的钱包地址:", wallet);
        assertEq(wallet, viaLib);
        assertEq(wallet.code.length, 0, unicode"推导出的地址并没有真部署代码,交易所只认公式");

        // 资金放在代理钱包地址上(该地址无代码,用 prank 代它授权)
        usdc.mint(wallet, 40 * U);
        vm.startPrank(wallet);
        usdc.approve(address(exchange), type(uint256).max);
        vm.stopPrank();
        _giveTokens(bob, tokenA, 100 * U);

        Order memory o = _mkOrder(wallet, tokenA, Side.BUY, 40 * U, 100 * U);
        o.signer = alice; // 真正签名的是 EOA alice,maker 是她的代理钱包
        o.signatureType = SignatureType.POLY_PROXY;
        _sign(ALICE_PK, o);
        Order memory bobSell = _sell(BOB_PK, tokenA, 100 * U, 30 * U, 0);
        _match(bobSell, o, 100 * U, 40 * U);

        assertEq(ctf.balanceOf(wallet, tokenA), 100 * U, unicode"头寸进入 proxy 钱包,不是 EOA");
        assertEq(ctf.balanceOf(alice, tokenA), 0);
        assertEq(usdc.balanceOf(bob), 40 * U);
        console.log(unicode"POLY_PROXY 订单成交,头寸落在推导出的 proxy 钱包地址");
    }

    function test_signature_polySafe_derivedWallet() public {
        address master = safeFactory.masterCopy();
        address wallet = exchange.getSafeAddress(alice);
        address viaLib = PolySafeLib.getSafeAddress(alice, master, address(safeFactory));
        console.log(unicode"== POLY_GNOSIS_SAFE ==");
        console.log("signer(EOA)           :", alice);
        console.log("safeFactory           :", address(safeFactory));
        console.log("masterCopy            :", master);
        console.log(unicode"CREATE2 推出的 Safe 地址:", wallet);
        assertEq(wallet, viaLib);

        usdc.mint(wallet, 40 * U);
        vm.startPrank(wallet);
        usdc.approve(address(exchange), type(uint256).max);
        vm.stopPrank();
        _giveTokens(bob, tokenA, 100 * U);

        Order memory o = _mkOrder(wallet, tokenA, Side.BUY, 40 * U, 100 * U);
        o.signer = alice;
        o.signatureType = SignatureType.POLY_GNOSIS_SAFE;
        _sign(ALICE_PK, o);
        _match(_sell(BOB_PK, tokenA, 100 * U, 30 * U, 0), o, 100 * U, 40 * U);
        assertEq(ctf.balanceOf(wallet, tokenA), 100 * U);
        console.log(unicode"POLY_GNOSIS_SAFE 订单成交,头寸落在推导出的 Safe 地址");
    }

    // =====================================================================
    // 8) 出错用例
    // =====================================================================
    function _prepNormal() internal returns (Order memory aliceBuy, Order memory bobSell) {
        _giveUSDC(alice, 100 * U);
        _giveTokens(bob, tokenA, 100 * U);
        aliceBuy = _buy(ALICE_PK, tokenA, 40 * U, 100 * U, 0);
        bobSell = _sell(BOB_PK, tokenA, 100 * U, 30 * U, 0);
    }

    function test_revert_invalidSignature_wrongKey() public {
        (, Order memory bobSell) = _prepNormal();
        Order memory o = _mkOrder(alice, tokenA, Side.BUY, 40 * U, 100 * U);
        _sign(BOB_PK, o); // maker 是 alice,却用 bob 的私钥签
        vm.expectRevert(ISignaturesEE.InvalidSignature.selector);
        _match(bobSell, o, 100 * U, 40 * U);
        console.log(unicode"用别人的私钥签 => revert InvalidSignature");
    }

    function test_revert_invalidSignature_tamperedAmount() public {
        (Order memory aliceBuy, Order memory bobSell) = _prepNormal();
        aliceBuy.takerAmount = 80 * U; // 签完名后偷改:愿意收的份额变少 = 价格变高
        vm.expectRevert(ISignaturesEE.InvalidSignature.selector);
        _match(bobSell, aliceBuy, 100 * U, 40 * U);
        console.log(unicode"签名后篡改金额 => revert InvalidSignature");
    }

    function test_revert_invalidSignature_signerNotMaker_EOA() public {
        (, Order memory bobSell) = _prepNormal();
        Order memory o = _mkOrder(alice, tokenA, Side.BUY, 40 * U, 100 * U);
        o.signer = bob; // EOA 类型要求 signer == maker
        _sign(BOB_PK, o);
        vm.expectRevert(ISignaturesEE.InvalidSignature.selector);
        _match(bobSell, o, 100 * U, 40 * U);
    }

    function test_revert_invalidSignature_proxyMismatch() public {
        (, Order memory bobSell) = _prepNormal();
        Order memory o = _mkOrder(makeAddr("notMyProxy"), tokenA, Side.BUY, 40 * U, 100 * U);
        o.signer = alice;
        o.signatureType = SignatureType.POLY_PROXY; // maker 不是 alice 按公式推出的代理地址
        _sign(ALICE_PK, o);
        vm.expectRevert(ISignaturesEE.InvalidSignature.selector);
        _match(bobSell, o, 100 * U, 40 * U);
    }

    function test_revert_notCrossing_normal() public {
        _giveUSDC(alice, 60 * U);
        _giveTokens(bob, tokenA, 100 * U);
        Order memory aliceBuy = _buy(ALICE_PK, tokenA, 60 * U, 100 * U, 0); // 买 0.60
        Order memory bobSell = _sell(BOB_PK, tokenA, 100 * U, 65 * U, 0); // 卖 0.65
        // 把买单当 taker、卖单当 maker
        vm.prank(operator);
        vm.expectRevert(ITradingEE.NotCrossing.selector);
        exchange.matchOrders(aliceBuy, _makers(bobSell), 60 * U, _fills(100 * U));
        console.log(unicode"BUY 0.60 vs SELL 0.65 => revert NotCrossing");
    }

    function test_revert_notCrossing_mint() public {
        _giveUSDC(alice, 60 * U);
        _giveUSDC(bob, 35 * U);
        Order memory aliceBuyA = _buy(ALICE_PK, tokenA, 60 * U, 100 * U, 0);
        Order memory bobBuyB = _buy(BOB_PK, tokenB, 35 * U, 100 * U, 0); // 0.60 + 0.35 < 1
        vm.expectRevert(ITradingEE.NotCrossing.selector);
        _match(bobBuyB, aliceBuyA, 35 * U, 60 * U);
        console.log(unicode"MINT: 0.60 + 0.35 < 1 => revert NotCrossing");
    }

    function test_revert_notCrossing_merge() public {
        _giveTokens(alice, tokenA, 100 * U);
        _giveTokens(bob, tokenB, 100 * U);
        Order memory aliceSellA = _sell(ALICE_PK, tokenA, 100 * U, 45 * U, 0);
        Order memory bobSellB = _sell(BOB_PK, tokenB, 100 * U, 60 * U, 0); // 0.45 + 0.60 > 1
        vm.expectRevert(ITradingEE.NotCrossing.selector);
        _match(bobSellB, aliceSellA, 100 * U, 100 * U);
        console.log(unicode"MERGE: 0.45 + 0.60 > 1 => revert NotCrossing");
    }

    function test_revert_mismatchedTokenIds_andInvalidComplement() public {
        _giveUSDC(alice, 100 * U);
        _giveTokens(bob, tokenB, 100 * U);
        // 买 A vs 卖 A':一买一卖(COMPLEMENTARY),tokenId 必须相同
        Order memory aliceBuyA = _buy(ALICE_PK, tokenA, 40 * U, 100 * U, 0);
        Order memory bobSellB = _sell(BOB_PK, tokenB, 100 * U, 30 * U, 0);
        vm.expectRevert(ITradingEE.MismatchedTokenIds.selector);
        _match(bobSellB, aliceBuyA, 100 * U, 40 * U);

        // 买 A vs 买 A(MINT 要求互为 complement):价格 0.60+0.40 交叉,但 tokenId 相同 => InvalidComplement
        _giveUSDC(bob, 40 * U);
        Order memory bobBuyA = _buy(BOB_PK, tokenA, 40 * U, 100 * U, 0);
        Order memory aliceBuyA60 = _buy(ALICE_PK, tokenA, 60 * U, 100 * U, 0);
        vm.expectRevert(IRegistryEE.InvalidComplement.selector);
        _match(bobBuyA, aliceBuyA60, 40 * U, 60 * U);
    }

    /// 手册 §8 勘误:matchOrders 的第一个参数是 taker。把买单当 taker、takerFill=50 USDC(要 100 A),
    /// 而卖单(maker)只给 25 A => 交易所手里的 A 不够 taker 的 taking => TooLittleTokensReceived
    function test_revert_tooLittleTokensReceived() public {
        _giveUSDC(alice, 50 * U);
        _giveTokens(bob, tokenA, 50 * U);
        Order memory aliceBuy = _buy(ALICE_PK, tokenA, 50 * U, 100 * U, 0); // 50 USDC 买 100 A
        Order memory bobSell = _sell(BOB_PK, tokenA, 50 * U, 25 * U, 0); // 50 A 换 25 USDC
        vm.prank(operator);
        vm.expectRevert(ITradingEE.TooLittleTokensReceived.selector);
        exchange.matchOrders(aliceBuy, _makers(bobSell), 50 * U, _fills(25 * U)); // bob 这边只出 25 A
        console.log(unicode"taker 要 100 A,maker 只给 25 A => revert TooLittleTokensReceived");

        // 正确写法:卖单当 taker(takerFill=50 A),买单当 maker(makerFill=25 USDC)
        _match(bobSell, aliceBuy, 50 * U, 25 * U);
        assertEq(ctf.balanceOf(alice, tokenA), 50 * U);
    }

    function test_revert_onlyOperator_andNotTaker() public {
        (Order memory aliceBuy, Order memory bobSell) = _prepNormal();
        vm.prank(alice);
        vm.expectRevert(IAuthEE.NotOperator.selector);
        exchange.matchOrders(bobSell, _makers(aliceBuy), 100 * U, _fills(40 * U));

        // 指定了 taker 的单,只有该 taker 自己(作为 msg.sender)才能成交
        Order memory restricted = _mkOrder(bob, tokenA, Side.SELL, 100 * U, 30 * U);
        restricted.taker = alice;
        _sign(BOB_PK, restricted);
        vm.expectRevert(ITradingEE.NotTaker.selector);
        _match(restricted, aliceBuy, 100 * U, 40 * U);
    }

    function test_revert_unregisteredToken() public {
        _giveUSDC(alice, 40 * U);
        _giveTokens(bob, tokenA, 100 * U);
        Order memory aliceBuy = _buy(ALICE_PK, 12345, 40 * U, 100 * U, 0); // 随便一个没登记的 tokenId
        // 直接校验:订单里的 tokenId 必须在 registry 里登记过
        vm.expectRevert(IRegistryEE.InvalidTokenId.selector);
        exchange.validateOrder(aliceBuy);
        // 走撮合时,先撞上的是 tokenId 不匹配(买 12345 vs 卖 A):校验顺序见 Trading._validateTakerAndMaker
        Order memory bobSell = _sell(BOB_PK, tokenA, 100 * U, 30 * U, 0);
        vm.expectRevert(ITradingEE.MismatchedTokenIds.selector);
        _match(bobSell, aliceBuy, 100 * U, 40 * U);
    }
}
