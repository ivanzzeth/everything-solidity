// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

import {console2 as console} from "forge-std/Test.sol";
import {Base} from "./Base.sol";
import {IConditionalTokens} from "../src/IConditionalTokens.sol";
import {MockUSDC} from "../src/MockUSDC.sol";

import {FeeModule} from "lib/exchange-fee-module/src/FeeModule.sol";
import {Order, Side, SignatureType} from "lib/exchange-fee-module/src/libraries/Structs.sol";

/// 只用到 Exchange 的这几个函数。CTFExchange 固定 solc 0.8.15,FeeModule 固定 0.8.30,
/// 不能放进同一个编译单元,所以这里用接口 + deployCode 按 artifact 部署真实的 CTFExchange。
interface IExchangeAdmin {
    function registerToken(uint256 token, uint256 complement, bytes32 conditionId) external;
    function addOperator(address operator) external;
}

/// @title 实验 4:真实 exchange-fee-module(Polymarket @ 1a3c31c,solc 0.8.30)
/// @notice 对应手册《06b 交易所手续费模块》§3:订单签名费率是"上限",FeeModule 作为 operator 事后退差额。
contract FeeModuleTest is Base {
    uint256 constant U = 1e6;
    uint256 constant ALICE_PK = 0xA11CE;
    uint256 constant BOB_PK = 0xB0B;

    IConditionalTokens ctf;
    MockUSDC usdc;
    FeeModule fm;
    address exchange;
    address alice;
    address bob;
    address minter = makeAddr("minter");
    uint256 tokenA;
    uint256 tokenB;
    uint256 salt;

    function setUp() public {
        alice = vm.addr(ALICE_PK);
        bob = vm.addr(BOB_PK);
        ctf = deployCTF();
        usdc = new MockUSDC();
        bytes32 qid = keccak256("fee-module");
        ctf.prepareCondition(ORACLE, qid, 2);
        bytes32 cond = ctf.getConditionId(ORACLE, qid, 2);
        tokenA = ctf.getPositionId(address(usdc), ctf.getCollectionId(bytes32(0), cond, 1));
        tokenB = ctf.getPositionId(address(usdc), ctf.getCollectionId(bytes32(0), cond, 2));

        // 真实 CTFExchange(0.8.15)按 artifact 部署;本合约是它的 admin
        exchange = deployCode(
            "CTFExchange.sol:CTFExchange", abi.encode(address(usdc), address(ctf), address(0), address(0))
        );
        IExchangeAdmin(exchange).registerToken(tokenA, tokenB, cond);
        fm = new FeeModule(exchange); // 本合约是 FeeModule 的 admin
        IExchangeAdmin(exchange).addOperator(address(fm)); // FeeModule 作为 Exchange 的 operator,手续费先打到它那里

        // 资金:alice 有 40 USDC(买单);bob 有 100 份 A(卖单)
        usdc.mint(alice, 40 * U);
        usdc.mint(minter, 100 * U);
        vm.startPrank(minter);
        usdc.approve(address(ctf), type(uint256).max);
        ctf.splitPosition(address(usdc), bytes32(0), cond, arr(1, 2), 100 * U);
        ctf.safeTransferFrom(minter, bob, tokenA, 100 * U, "");
        vm.stopPrank();
        for (uint256 i; i < 2; i++) {
            address u = i == 0 ? alice : bob;
            vm.startPrank(u);
            usdc.approve(exchange, type(uint256).max);
            ctf.setApprovalForAll(exchange, true);
            vm.stopPrank();
        }
    }

    function _order(uint256 pk, Side side, uint256 makerAmount, uint256 takerAmount, uint256 feeBps)
        internal
        returns (Order memory o)
    {
        o = Order({
            salt: ++salt,
            maker: vm.addr(pk),
            signer: vm.addr(pk),
            taker: address(0),
            tokenId: tokenA,
            makerAmount: makerAmount,
            takerAmount: takerAmount,
            expiration: 0,
            nonce: 0,
            feeRateBps: feeBps,
            side: side,
            signatureType: SignatureType.EOA,
            signature: ""
        });
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, fm.exchange().hashOrder(o));
        o.signature = abi.encodePacked(r, s, v);
    }

    // 手册 06b §3:alice 挂买单 买 100 份 @0.40(40 USDC),签名费率 200bps => Exchange 收 2.0 份。
    /// 运营方"意图费" = intent:退款 = max(0, 2.0 - intent)。FeeModule 自己净收 = 2.0 - 退款。
    function _runMakerBuy(uint256 intent) internal returns (uint256 aliceA, uint256 fmA) {
        Order memory aliceBuy = _order(ALICE_PK, Side.BUY, 40 * U, 100 * U, 200);
        Order memory bobSell = _order(BOB_PK, Side.SELL, 100 * U, 30 * U, 0);
        Order[] memory makers = new Order[](1);
        makers[0] = aliceBuy;
        uint256[] memory fills = new uint256[](1);
        fills[0] = 40 * U;
        uint256[] memory feeIntents = new uint256[](1);
        feeIntents[0] = intent;

        // matchOrders(taker, makers, takerFillAmount, takerReceiveAmount, makerFillAmounts, takerFeeAmount, makerFeeAmounts)
        fm.matchOrders(bobSell, makers, 100 * U, 40 * U, fills, 0, feeIntents);
        aliceA = ctf.balanceOf(alice, tokenA);
        fmA = ctf.balanceOf(address(fm), tokenA);
    }

    function test_refund_makerBuy_intent1_5() public {
        (uint256 aliceA, uint256 fmA) = _runMakerBuy(1_500_000);
        console.log(unicode"买 100 份 @0.40,签名费率 200bps,意图费 1.5:");
        console.log(unicode"  Exchange 先收 2.000000 份;退给 alice 0.500000 份;FeeModule 净收", fmA);
        console.log(unicode"  alice 最终持有 A =", aliceA);
        assertEq(fmA, 1_500_000, unicode"FeeModule 净收 1.5 份");
        assertEq(aliceA, 100 * U - 1_500_000, unicode"alice = 100 - 2.0 + 0.5 = 98.5 份");
        assertEq(ctf.balanceOf(exchange, tokenA), 0, unicode"交易所不持仓");
    }

    function test_refund_makerBuy_intent0_refundsAll() public {
        (uint256 aliceA, uint256 fmA) = _runMakerBuy(0);
        assertEq(fmA, 0, unicode"意图费 0 => 全额退");
        assertEq(aliceA, 100 * U);
    }

    function test_refund_makerBuy_intentAboveSigned_capped() public {
        (uint256 aliceA, uint256 fmA) = _runMakerBuy(2_500_000); // 高于签名费率能收的 2.0
        console.log(unicode"意图费 2.5 > 签名上限 2.0 => 退款 0,实收仍封顶 2.0:FeeModule 净收", fmA);
        assertEq(fmA, 2 * U, unicode"不会多收:封顶在 Exchange 按签名费率算的 2.0");
        assertEq(aliceA, 98 * U);
    }

    // 手册 06b §3 第二个例子:卖 100 份 @0.70、200bps => Exchange 收 0.6 USDC;意图 0.4 => 退 0.2
    function test_refund_takerSell_0_7() public {
        // 额外给 alice 70 USDC 作为买单资金
        usdc.mint(alice, 30 * U); // 她已有 40,凑 70
        Order memory aliceBuy = _order(ALICE_PK, Side.BUY, 70 * U, 100 * U, 0); // 买 100 @0.70,无费率
        Order memory bobSell = _order(BOB_PK, Side.SELL, 100 * U, 70 * U, 200); // 卖 100 @0.70,200bps(taker)
        Order[] memory makers = new Order[](1);
        makers[0] = aliceBuy;
        uint256[] memory fills = new uint256[](1);
        fills[0] = 70 * U;
        uint256[] memory zero = new uint256[](1);

        uint256 bobUsdc0 = usdc.balanceOf(bob);
        fm.matchOrders(bobSell, makers, 100 * U, 70 * U, fills, 400_000, zero); // taker 意图费 0.4 USDC
        uint256 bobGot = usdc.balanceOf(bob) - bobUsdc0;
        console.log(unicode"卖 100 份 @0.70,200bps:Exchange 收 0.6 USDC,意图费 0.4 => 退 0.2");
        console.log(unicode"  bob 实得 USDC =", bobGot, unicode"(70 - 0.6 + 0.2 = 69.6);FeeModule 净收", usdc.balanceOf(address(fm)));
        assertEq(bobGot, 69_600_000);
        assertEq(usdc.balanceOf(address(fm)), 400_000);
    }

    function test_onlyAdminCanMatch_andWithdraw() public {
        _runMakerBuy(1_500_000);
        vm.prank(alice);
        vm.expectRevert();
        fm.withdrawFees(alice, tokenA, 1);
        // admin 可提走净收入
        fm.withdrawFees(makeAddr("treasury"), tokenA, 1_500_000);
        assertEq(ctf.balanceOf(makeAddr("treasury"), tokenA), 1_500_000);
        assertEq(ctf.balanceOf(address(fm), tokenA), 0);
    }
}
