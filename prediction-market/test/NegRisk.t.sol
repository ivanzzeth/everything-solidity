// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

import {console2 as console} from "forge-std/Test.sol";
import {Base} from "./Base.sol";
import {IConditionalTokens} from "../src/IConditionalTokens.sol";
import {MockUSDC} from "../src/MockUSDC.sol";

import {NegRiskAdapter, INegRiskAdapterEE} from "lib/neg-risk-ctf-adapter/src/NegRiskAdapter.sol";
import {NegRiskOperator, INegRiskOperatorEE} from "lib/neg-risk-ctf-adapter/src/NegRiskOperator.sol";
import {NegRiskIdLib} from "lib/neg-risk-ctf-adapter/src/libraries/NegRiskIdLib.sol";
import {IAuthEE} from "lib/neg-risk-ctf-adapter/src/modules/interfaces/IAuth.sol";
import {IMarketStateManagerEE} from "lib/neg-risk-ctf-adapter/src/modules/MarketDataManager.sol";

/// WCOL 只需要 balanceOf(直接 import WrappedCollateral 会因路径重映射被 solc 当成两个不同的单元)
interface IBal {
    function balanceOf(address) external view returns (uint256);
}

/// @notice NegRisk 实验共用的环境:真 CTF(0.5.10) + 真 NegRiskAdapter(0.8.19) + mock USDC(6 位小数)
abstract contract NegRiskFixture is Base {
    uint256 internal constant U6 = 1e6; // 1 USDC

    MockUSDC internal usdc;
    IConditionalTokens internal ctf;
    NegRiskAdapter internal nr;
    IBal internal wcol;

    // 手册 06 的 Python 用 0x11..11 当 oracle 算 marketId,这里取同一个(marketId 与 adapter 地址无关,可逐字节对拍)
    address internal constant PY_ORACLE = address(0x1111111111111111111111111111111111111111);
    address internal vault = makeAddr("vault");
    address internal user = makeAddr("user"); // 手册里的 U:持有 NO(A)
    address internal mm = makeAddr("marketMaker"); // 手册里的 M:拿走 U 不要的 YES

    bytes32 internal marketId;
    bytes32[] internal q; // questionId[i],i=0,1,2 即候选人 A、B、C

    function setUp() public virtual {
        ctf = deployCTF();
        usdc = new MockUSDC();
        nr = new NegRiskAdapter(address(ctf), address(usdc), vault); // 本测试合约是部署者 => 是 adapter 的 admin
        wcol = IBal(address(nr.wcol()));
        vm.label(address(nr), "NegRiskAdapter");
        vm.label(address(wcol), "WCOL");
    }

    // ---- 建市场 ----
    function _newMarket(address oracle_, uint256 feeBips, uint256 n) internal returns (bytes32 mid) {
        vm.prank(oracle_);
        mid = nr.prepareMarket(feeBips, "US-president");
        for (uint256 i; i < n; i++) {
            vm.prank(oracle_);
            q.push(nr.prepareQuestion(mid, ""));
        }
        marketId = mid;
    }

    function yes(uint256 i) internal view returns (uint256) {
        return nr.getPositionId(q[i], true);
    }

    function no(uint256 i) internal view returns (uint256) {
        return nr.getPositionId(q[i], false);
    }

    function cond(uint256 i) internal view returns (bytes32) {
        return nr.getConditionId(q[i]);
    }

    function _approveAdapter(address who) internal {
        vm.prank(who);
        ctf.setApprovalForAll(address(nr), true);
    }

    /// 让 who 持有 amount 份 NO(i):who 拿 amount USDC 经 adapter.splitPosition 拆出 YES(i)+NO(i),把 YES(i) 卖(转)给 mm
    function _giveNo(address who, uint256 i, uint256 amount) internal {
        bytes32 c = cond(i);
        uint256 y = yes(i);
        usdc.mint(who, amount);
        vm.startPrank(who);
        usdc.approve(address(nr), type(uint256).max);
        nr.splitPosition(c, amount);
        ctf.safeTransferFrom(who, mm, y, amount, "");
        vm.stopPrank();
        _approveAdapter(who);
        _approveAdapter(mm);
    }

    function _bal(address who, uint256 id) internal view returns (uint256) {
        return ctf.balanceOf(who, id);
    }

    function _logHoldings(string memory title, address who, uint256 n) internal view {
        console.log(title);
        console.log(string.concat("  USDC = ", _f6(usdc.balanceOf(who))));
        for (uint256 i; i < n; i++) {
            uint256 y = _bal(who, yes(i));
            uint256 nn = _bal(who, no(i));
            if (y > 0) console.log(string.concat("  YES(", _name(i), ") = ", _f6(y)));
            if (nn > 0) console.log(string.concat("  NO(", _name(i), ")  = ", _f6(nn)));
        }
    }

    function _name(uint256 i) internal pure returns (string memory) {
        bytes memory b = new bytes(1);
        b[0] = bytes1(uint8(65 + i));
        return string(b);
    }

    function _f6(uint256 x) internal pure returns (string memory) {
        string memory frac = vm.toString(x % 1e6);
        while (bytes(frac).length < 6) frac = string.concat("0", frac);
        return string.concat(vm.toString(x / 1e6), ".", frac);
    }
}

/// @title 实验 3:真实 neg-risk-ctf-adapter(Polymarket @ f78b35b,solc 0.8.19)
/// @notice 对应手册《06 NegRisk 多结果市场》§3-§4 的带数字例子。
contract NegRiskTest is NegRiskFixture {
    // 手册 06 §4 的 Python 输出
    bytes32 constant PY_MARKET_ID = 0x48a8e31b491494f78cdd1d84f03de82be4f0b7ffc6c495689cf045c7bf9ae200;
    address constant PY_BURN = 0xa5Ef39C3D3e10d0B270233af41CaC69796B12966;

    // ------------------------------------------------------------------
    // ID 编码
    // ------------------------------------------------------------------
    function test_ids_marketAndQuestionEncoding() public {
        _newMarket(PY_ORACLE, 0, 3);
        console.log("oracle = 0x1111..1111, feeBips = 0, metadata = 'US-president'");
        console.log("marketId:");
        console.logBytes32(marketId);
        assertEq(marketId, PY_MARKET_ID, "marketId == Python");
        assertEq(uint8(uint256(marketId)), 0, unicode"marketId 最后一字节恒为 0(给 questionIndex 留位置)");
        assertEq(marketId, NegRiskIdLib.getMarketId(PY_ORACLE, 0, bytes("US-president")));

        for (uint256 i; i < 3; i++) {
            console.log(string.concat("question ", _name(i), " questionId:"));
            console.logBytes32(q[i]);
            console.log(unicode"  末字节(questionIndex) =", uint8(uint256(q[i])));
            assertEq(uint8(uint256(q[i])), i, unicode"questionId 末字节 = index");
            assertEq(NegRiskIdLib.getMarketId(q[i]), marketId, "getMarketId(q) == marketId");
            assertEq(q[i], bytes32(uint256(marketId) + i));
            // 条件的 oracle 恒为 adapter 自己、槽数恒为 2
            assertEq(cond(i), keccak256(abi.encodePacked(address(nr), q[i], uint256(2))), "conditionId");
            assertEq(ctf.getOutcomeSlotCount(cond(i)), 2);
        }
        // 仓位的抵押品是 WCOL 而不是 USDC
        uint256 expectYes = ctf.getPositionId(address(wcol), ctf.getCollectionId(bytes32(0), cond(0), 1));
        uint256 wrongYes = ctf.getPositionId(address(usdc), ctf.getCollectionId(bytes32(0), cond(0), 1));
        assertEq(yes(0), expectYes);
        assertTrue(yes(0) != wrongYes, unicode"同一个 questionId,抵押品是 WCOL => positionId 不同于普通 CTF+USDC");

        console.log("NO_TOKEN_BURN_ADDRESS:", nr.NO_TOKEN_BURN_ADDRESS());
        assertEq(nr.NO_TOKEN_BURN_ADDRESS(), PY_BURN);
        assertEq(nr.NO_TOKEN_BURN_ADDRESS(), address(bytes20(keccak256("NO_TOKEN_BURN_ADDRESS"))));

        assertEq(nr.getOracle(marketId), PY_ORACLE);
        assertEq(nr.getQuestionCount(marketId), 3);
    }

    /// 手册 §3.1:questionCount 放在 MarketData 最高字节,实际上限 255 个问题(第 256 个 prepareQuestion 算术溢出)
    function test_questionLimit_255() public {
        vm.prank(PY_ORACLE);
        bytes32 mid = nr.prepareMarket(0, "many");
        for (uint256 i; i < 255; i++) {
            vm.prank(PY_ORACLE);
            nr.prepareQuestion(mid, "");
        }
        assertEq(nr.getQuestionCount(mid), 255);
        vm.prank(PY_ORACLE);
        vm.expectRevert(); // Panic(0x11):checked 加法溢出
        nr.prepareQuestion(mid, "");
        console.log(unicode"第 255 个问题成功,第 256 个 prepareQuestion => revert(算术溢出),与手册推导一致");
    }

    function test_prepare_permissions() public {
        _newMarket(PY_ORACLE, 0, 1);
        // 同一 (oracle, feeBips, metadata) 不能重复建市场
        vm.prank(PY_ORACLE);
        vm.expectRevert(IMarketStateManagerEE.MarketAlreadyPrepared.selector);
        nr.prepareMarket(0, "US-president");
        // 手续费超过 100%
        vm.prank(PY_ORACLE);
        vm.expectRevert(IMarketStateManagerEE.FeeBipsOutOfBounds.selector);
        nr.prepareMarket(10_001, "x");
        // 只有该市场的 oracle 能加问题
        vm.expectRevert(IMarketStateManagerEE.OnlyOracle.selector);
        nr.prepareQuestion(marketId, "");
        // 只有该市场的 oracle 能报结果
        vm.expectRevert(IMarketStateManagerEE.OnlyOracle.selector);
        nr.reportOutcome(q[0], true);
        // 不存在的市场
        vm.expectRevert(IMarketStateManagerEE.MarketNotPrepared.selector);
        nr.prepareQuestion(bytes32(uint256(1) << 8), "");
    }

    // ------------------------------------------------------------------
    // convertPositions:手册 §4.1 的转换表(amount = 100 USDC)
    // ------------------------------------------------------------------
    function test_convert_table_100usdc() public {
        _newMarket(PY_ORACLE, 0, 3);
        uint256 amt = 100 * U6;
        console.log(unicode"== 三个候选人 A/B/C,amount = 100 USDC,feeBips = 0 ==");

        // (1) NO(A) -> YES(B) + YES(C),0 USDC
        uint256 s = vm.snapshotState();
        _giveNo(user, 0, amt);
        _logHoldings(unicode"[转换前] U 持有 NO(A) x100", user, 3);
        vm.prank(user);
        nr.convertPositions(marketId, 1, amt); // indexSet 0b001
        _logHoldings(unicode"[转换后 indexSet=0b001] NO(A) -> ", user, 3);
        assertEq(usdc.balanceOf(user), 0, unicode"m=1 => 抵押品 (m-1)*amount = 0");
        assertEq(_bal(user, yes(1)), amt, "YES(B)=100");
        assertEq(_bal(user, yes(2)), amt, "YES(C)=100");
        assertEq(_bal(user, no(0)), 0, unicode"NO(A) 已交出");
        assertEq(_bal(user, yes(0)), 0);
        _assertAdapterEmpty();
        vm.revertToState(s);

        // (2) NO(A)+NO(B) -> 100 USDC + YES(C) x100
        s = vm.snapshotState();
        _giveNo(user, 0, amt);
        _giveNo(user, 1, amt);
        vm.prank(user);
        nr.convertPositions(marketId, 3, amt); // 0b011
        _logHoldings(unicode"[转换后 indexSet=0b011] NO(A)+NO(B) -> ", user, 3);
        assertEq(usdc.balanceOf(user), 100 * U6, "(m-1)*amount = 100 USDC");
        assertEq(_bal(user, yes(2)), amt, "YES(C)=100");
        assertEq(_bal(user, yes(0)) + _bal(user, yes(1)), 0);
        _assertAdapterEmpty();
        vm.revertToState(s);

        // (3) 三个 NO 全换 -> 200 USDC,无持仓
        s = vm.snapshotState();
        _giveNo(user, 0, amt);
        _giveNo(user, 1, amt);
        _giveNo(user, 2, amt);
        vm.prank(user);
        nr.convertPositions(marketId, 7, amt); // 0b111
        _logHoldings(unicode"[转换后 indexSet=0b111] NO(A)+NO(B)+NO(C) -> ", user, 3);
        assertEq(usdc.balanceOf(user), 200 * U6, "(3-1)*amount = 200 USDC");
        for (uint256 i; i < 3; i++) {
            assertEq(_bal(user, yes(i)), 0);
            assertEq(_bal(user, no(i)), 0);
        }
        _assertAdapterEmpty();
        // 被"销毁"的 NO 去了 NO_TOKEN_BURN_ADDRESS:用户交出的 3x100
        assertEq(_bal(nr.NO_TOKEN_BURN_ADDRESS(), no(0)), amt);
        vm.revertToState(s);
    }

    /// 转换后 Adapter 自己不留任何条件代币、也不留 WCOL
    function _assertAdapterEmpty() internal view {
        for (uint256 i; i < q.length; i++) {
            assertEq(_bal(address(nr), yes(i)), 0, "adapter holds no YES");
            assertEq(_bal(address(nr), no(i)), 0, "adapter holds no NO");
        }
        assertEq(wcol.balanceOf(address(nr)), 0, "adapter holds no WCOL");
    }

    /// 手续费:feeBips=100(1%),换 NO(A)+NO(B),amount=100 => 用户 99 USDC + 99 YES(C),Vault 1 USDC + 1 YES(C)
    function test_convert_fee_100bips() public {
        _newMarket(PY_ORACLE, 100, 3);
        uint256 amt = 100 * U6;
        _giveNo(user, 0, amt);
        _giveNo(user, 1, amt);
        vm.prank(user);
        nr.convertPositions(marketId, 3, amt);

        _logHoldings(unicode"[feeBips=100] 用户 U", user, 3);
        _logHoldings(unicode"[feeBips=100] Vault", vault, 3);
        assertEq(usdc.balanceOf(user), 99 * U6, unicode"用户得 99 USDC");
        assertEq(_bal(user, yes(2)), 99 * U6, unicode"用户得 99 YES(C)");
        assertEq(usdc.balanceOf(vault), 1 * U6, unicode"Vault 得 1 USDC");
        assertEq(_bal(vault, yes(2)), 1 * U6, unicode"Vault 得 1 YES(C)");
        _assertAdapterEmpty();
    }

    /// 费用 = amount * feeBips / 10_000 向下取整:极小额度手续费会被舍成 0(利好用户)
    function test_convert_fee_roundsDown() public {
        _newMarket(PY_ORACLE, 100, 3);
        _giveNo(user, 0, 99);
        _giveNo(user, 1, 99);
        vm.prank(user);
        nr.convertPositions(marketId, 3, 99); // 99*100/10000 = 0
        assertEq(usdc.balanceOf(vault), 0);
        assertEq(usdc.balanceOf(user), 99, unicode"99 个原始单位:fee 舍成 0,用户全拿");
        console.log(unicode"amount=99(原始单位),feeBips=100 => fee = floor(99*100/10000) = 0");
    }

    function test_convert_revert_cases() public {
        _newMarket(PY_ORACLE, 0, 3);
        _giveNo(user, 0, 100 * U6);
        vm.startPrank(user);
        vm.expectRevert(INegRiskAdapterEE.InvalidIndexSet.selector);
        nr.convertPositions(marketId, 0, 100 * U6); // indexSet = 0
        vm.expectRevert(INegRiskAdapterEE.InvalidIndexSet.selector);
        nr.convertPositions(marketId, 8, 100 * U6); // 0b1000 >= 2^3
        vm.expectRevert(IMarketStateManagerEE.MarketNotPrepared.selector);
        nr.convertPositions(bytes32(uint256(2) << 8), 1, 1); // 不存在的市场
        vm.stopPrank();
        // 没有 NO(B) 却要换 0b011 => 余额不足 revert
        vm.prank(user);
        vm.expectRevert();
        nr.convertPositions(marketId, 3, 100 * U6);
        // 没授权 adapter 的人
        address stranger = makeAddr("stranger");
        vm.prank(stranger);
        vm.expectRevert();
        nr.convertPositions(marketId, 1, 100 * U6);
        // amount=0 直接返回,不报错
        vm.prank(user);
        nr.convertPositions(marketId, 1, 0);
        // 只有一个问题的市场不可转换
        vm.prank(address(0x2222));
        bytes32 m2 = nr.prepareMarket(0, "single");
        vm.prank(address(0x2222));
        nr.prepareQuestion(m2, "");
        vm.prank(user);
        vm.expectRevert(INegRiskAdapterEE.NoConvertiblePositions.selector);
        nr.convertPositions(m2, 1, 1);
    }

    // ------------------------------------------------------------------
    // 手册 §4.2:四种结局下,转换前后的兑付对比
    // ------------------------------------------------------------------
    /// 返回 (U 最终拿到的 USDC, WCOL 合约里剩余的真 USDC)。winner: 0/1/2 = A/B/C 赢,3 = 无人赢
    function _scenario(uint256 winner, bool convert) internal returns (uint256 uUsdc, uint256 wcolReserve) {
        _giveNo(user, 0, 100 * U6); // U 持 NO(A) x100;M 持 YES(A) x100
        if (convert) {
            vm.prank(user);
            nr.convertPositions(marketId, 1, 100 * U6);
        }
        for (uint256 i; i < 3; i++) {
            vm.prank(PY_ORACLE);
            nr.reportOutcome(q[i], i == winner);
        }
        _redeemAll(user);
        _redeemAll(mm);
        uUsdc = usdc.balanceOf(user);
        wcolReserve = usdc.balanceOf(address(wcol));
    }

    function _redeemAll(address who) internal {
        for (uint256 i; i < 3; i++) {
            uint256 y = _bal(who, yes(i));
            uint256 nn = _bal(who, no(i));
            if (y + nn == 0) continue;
            bytes32 c = cond(i);
            uint256[] memory amounts = arr(y, nn);
            vm.prank(who);
            nr.redeemPositions(c, amounts);
        }
    }

    function test_convert_fourOutcomes_payoffComparison() public {
        _newMarket(PY_ORACLE, 0, 3);
        string[4] memory names = ["A wins", "B wins", "C wins", "nobody wins"];
        uint256[4] memory expectHold = [uint256(0), 100 * U6, 100 * U6, 100 * U6];
        uint256[4] memory expectConv = [uint256(0), 100 * U6, 100 * U6, 0];
        uint256[4] memory expectReserve = [uint256(0), 0, 0, 100 * U6];

        console.log(unicode"== U 持 NO(A)x100:原样持有 vs 转成 YES(B)+YES(C) ==");
        for (uint256 w; w < 4; w++) {
            uint256 s = vm.snapshotState();
            (uint256 hold,) = _scenario(w, false);
            vm.revertToState(s);
            s = vm.snapshotState();
            (uint256 conv, uint256 reserve) = _scenario(w, true);
            vm.revertToState(s);

            console.log(
                string.concat(
                    names[w], unicode": 原样持 NO(A) -> ", _f6(hold), unicode" | 转换后 -> ", _f6(conv),
                    unicode" | WCOL 剩余真 USDC(转换后) = ", _f6(reserve)
                )
            );
            assertEq(hold, expectHold[w], "hold payoff");
            assertEq(conv, expectConv[w], "converted payoff");
            assertEq(reserve, expectReserve[w], "WCOL reserve");
        }
    }

    // ------------------------------------------------------------------
    // 手册 §0/§4:N=10 的资金占用
    // ------------------------------------------------------------------
    // 套利场景:10 个候选人的 YES 价格之和 1.05(每个 0.105),套利者买齐 10 个 NO @0.895 各 100 份。
    /// 不转换:占用 895 USDC 直到全部结算,届时回收 900;
    /// 转换(indexSet=2^10-1):立刻拿回 (10-1)*100 = 900 USDC,占用变成 -5(提前锁定利润)
    function test_convert_N10_capitalOccupancy() public {
        _newMarket(PY_ORACLE, 0, 10);
        uint256 amt = 100 * U6;
        uint256 all = (1 << 10) - 1;
        for (uint256 i; i < 10; i++) {
            _giveNo(user, i, amt);
        }
        // 买入成本(价格不是合约的一部分,是链下撮合的结果):10 x 100 x 0.895 = 895
        uint256 cost = 10 * 100 * 895 * U6 / 1000;
        assertEq(cost, 895 * U6);

        vm.prank(user);
        nr.convertPositions(marketId, all, amt);
        _logHoldings(unicode"[N=10, 十个 NO 全换] 用户", user, 10);
        assertEq(usdc.balanceOf(user), 900 * U6, unicode"(N-1)*amount = 900 USDC 立刻到账");
        for (uint256 i; i < 10; i++) {
            assertEq(_bal(user, yes(i)) + _bal(user, no(i)), 0);
        }
        console.log(unicode"不转换: 占用 895 USDC 直到全部结算后回收 900(profit 5)");
        console.log(unicode"转换后: 立刻回收 900 USDC => 净占用 = 895 - 900 = -5(即刻锁定利润,0 占用)");
        assertEq(int256(cost) - int256(usdc.balanceOf(user)), -5 * int256(U6));
    }

    /// N=10:1 个 NO(A) 换成 9 个 YES(其余候选人各一份)
    function test_convert_N10_oneNoBecomesNineYes() public {
        _newMarket(PY_ORACLE, 0, 10);
        _giveNo(user, 0, 100 * U6);
        vm.prank(user);
        nr.convertPositions(marketId, 1, 100 * U6);
        uint256 kinds;
        for (uint256 i; i < 10; i++) {
            if (_bal(user, yes(i)) == 100 * U6) kinds++;
        }
        console.log(unicode"N=10:NO(A) x100 -> 持有的 YES 种类 =", kinds);
        assertEq(kinds, 9);
        assertEq(usdc.balanceOf(user), 0);
    }

    /// 三个候选人时,YES 总价 > 1 的套利:同样 m=N 全换拿回 (N-1)
    function test_convert_allNo_returnsNminus1_forN3() public {
        _newMarket(PY_ORACLE, 0, 3);
        for (uint256 i; i < 3; i++) {
            _giveNo(user, i, 100 * U6);
        }
        vm.prank(user);
        nr.convertPositions(marketId, 7, 100 * U6);
        assertEq(usdc.balanceOf(user), 200 * U6);
    }

    // ------------------------------------------------------------------
    // 守恒 / 平凡操作
    // ------------------------------------------------------------------
    function test_adapter_split_merge_redeem() public {
        _newMarket(PY_ORACLE, 0, 3);
        usdc.mint(user, 10 * U6);
        vm.startPrank(user);
        usdc.approve(address(nr), type(uint256).max);
        ctf.setApprovalForAll(address(nr), true);
        bytes32 c = cond(0);
        nr.splitPosition(c, 10 * U6);
        assertEq(_bal(user, yes(0)), 10 * U6);
        assertEq(_bal(user, no(0)), 10 * U6);
        assertEq(usdc.balanceOf(address(wcol)), 10 * U6, unicode"真 USDC 存在 WCOL 合约里");
        nr.mergePositions(c, 10 * U6);
        assertEq(usdc.balanceOf(user), 10 * U6);
        vm.stopPrank();
        assertEq(usdc.balanceOf(address(wcol)), 0);
        // 没有转换发生时,WCOL 合约里的 USDC = CTF 里 WCOL 的数量(官方不变量测试的前提)
        assertEq(usdc.balanceOf(address(wcol)), wcol.balanceOf(address(ctf)));
    }
}

/// @title NegRiskOperator:flag / emergencyResolve 的权限与延时(以真实源码为准)
contract NegRiskOperatorTest is NegRiskFixture {
    NegRiskOperator internal op;
    address internal umaOracle = makeAddr("umaCtfAdapter"); // 现实里是 UmaCtfAdapter,这里用 EOA 代替
    address internal rando = makeAddr("rando");
    bytes32[3] internal req;

    function setUp() public override {
        super.setUp();
        op = new NegRiskOperator(address(nr)); // 本合约是 Operator 的 admin
        op.setOracle(umaOracle);
        marketId = op.prepareMarket(0, "Election");
        for (uint256 i; i < 3; i++) {
            req[i] = keccak256(abi.encode("request", i));
            q.push(op.prepareQuestion(marketId, "", req[i]));
        }
    }

    function test_operator_isTheMarketOracle_andDelayIsZero() public view {
        assertEq(nr.getOracle(marketId), address(op), unicode"市场的 oracle 是 Operator,不是 UMA");
        assertEq(op.DELAY_PERIOD(), 0, unicode"代码里 DELAY_PERIOD = 0(仓库文档仍写 1 小时)");
        console.log(unicode"DELAY_PERIOD =", op.DELAY_PERIOD());
    }

    function test_operator_happyPath_reportThenResolveImmediately() public {
        vm.prank(umaOracle);
        op.reportPayouts(req[0], arr(1, 0)); // A: YES
        vm.prank(rando); // resolveQuestion 无权限限制,任何人可调
        op.resolveQuestion(q[0]);
        assertTrue(nr.getDetermined(marketId), unicode"市场已 determined");
        assertEq(nr.getResult(marketId), 0, unicode"赢家 index = 0(A)");
        assertEq(ctf.payoutNumerators(cond(0), 0), 1);
        assertEq(ctf.payoutDenominator(cond(0)), 1);
        console.log(unicode"UMA 上报 -> 同一区块内任何人 resolveQuestion 成功(DELAY_PERIOD=0)");
        // B 报 NO
        vm.prank(umaOracle);
        op.reportPayouts(req[1], arr(0, 1));
        op.resolveQuestion(q[1]);
        assertEq(ctf.payoutNumerators(cond(1), 1), 1);
        assertTrue(nr.getDetermined(marketId));
    }

    function test_operator_reportPayouts_validation() public {
        vm.prank(rando);
        vm.expectRevert(INegRiskOperatorEE.OnlyOracle.selector);
        op.reportPayouts(req[0], arr(1, 0));

        vm.startPrank(umaOracle);
        vm.expectRevert(INegRiskOperatorEE.InvalidPayouts.selector);
        op.reportPayouts(req[0], arr(1, 1)); // 平局 [1,1] 被拒(UMA 适配器对 0.5 价会报 [1,1])
        vm.expectRevert(INegRiskOperatorEE.InvalidPayouts.selector);
        op.reportPayouts(req[0], arr(0, 0));
        vm.expectRevert(INegRiskOperatorEE.InvalidPayouts.selector);
        op.reportPayouts(req[0], arr(1, 0, 0)); // 长度不是 2
        vm.expectRevert(INegRiskOperatorEE.InvalidRequestId.selector);
        op.reportPayouts(keccak256("unknown"), arr(1, 0));
        op.reportPayouts(req[0], arr(1, 0));
        vm.expectRevert(INegRiskOperatorEE.QuestionAlreadyReported.selector);
        op.reportPayouts(req[0], arr(0, 1));
        vm.stopPrank();
        console.log(unicode"[1,1] / [0,0] / 长度3 / 未知 requestId / 重复上报 均被拒");
    }

    function test_operator_resolveBeforeReport_reverts() public {
        vm.expectRevert(INegRiskOperatorEE.ResultNotAvailable.selector);
        op.resolveQuestion(q[0]);
    }

    function test_operator_flag_blocksResolve_andOnlyAdminCanFlag() public {
        vm.prank(umaOracle);
        op.reportPayouts(req[0], arr(1, 0));

        vm.prank(rando);
        vm.expectRevert(IAuthEE.NotAdmin.selector);
        op.flagQuestion(q[0]);

        op.flagQuestion(q[0]); // admin = 本合约
        assertGt(op.flaggedAt(q[0]), 0);
        vm.expectRevert(INegRiskOperatorEE.OnlyNotFlagged.selector);
        op.resolveQuestion(q[0]); // 被 flag 的问题,普通 resolve 被拦
        vm.expectRevert(INegRiskOperatorEE.OnlyNotFlagged.selector);
        op.flagQuestion(q[0]); // 重复 flag 也不行

        op.unflagQuestion(q[0]);
        op.resolveQuestion(q[0]); // 解除 flag 后可正常 resolve
        assertTrue(nr.getDetermined(marketId));
        vm.expectRevert(INegRiskOperatorEE.OnlyFlagged.selector);
        op.unflagQuestion(q[1]); // 没被 flag 的不能 unflag
    }

    function test_operator_emergencyResolve_permissions_andNoDelay() public {
        // 未 flag 不能紧急结算
        vm.expectRevert(INegRiskOperatorEE.OnlyFlagged.selector);
        op.emergencyResolveQuestion(q[1], true);

        op.flagQuestion(q[1]);
        // 非 admin 不行
        vm.prank(rando);
        vm.expectRevert(IAuthEE.NotAdmin.selector);
        op.emergencyResolveQuestion(q[1], true);
        // admin:flag 之后立刻可结算(DELAY_PERIOD=0),且完全不看 UMA 是否上报过
        assertEq(op.reportedAt(q[1]), 0, unicode"UMA 从未上报");
        op.emergencyResolveQuestion(q[1], true);
        assertTrue(nr.getDetermined(marketId));
        assertEq(nr.getResult(marketId), 1, unicode"admin 一人说了算:B 赢");
        assertEq(ctf.payoutNumerators(cond(1), 0), 1);
        console.log(unicode"flag -> 同一区块 emergencyResolve 成功;admin 不经 UMA 直接定输赢(信任点)");
    }

    /// 两个问题都被判 YES:第二个 revert(MarketAlreadyDetermined),Operator 的 resolveQuestion 跟着 revert
    function test_operator_twoYes_secondReverts() public {
        vm.startPrank(umaOracle);
        op.reportPayouts(req[0], arr(1, 0));
        op.reportPayouts(req[1], arr(1, 0));
        vm.stopPrank();
        op.resolveQuestion(q[0]);
        vm.expectRevert(IMarketStateManagerEE.MarketAlreadyDetermined.selector);
        op.resolveQuestion(q[1]);
        console.log(unicode"两个问题都 YES => 第二个 resolve revert MarketAlreadyDetermined");
    }

    function test_operator_setOracle_once_andOnlyAdmin() public {
        vm.expectRevert(INegRiskOperatorEE.OracleAlreadyInitialized.selector);
        op.setOracle(rando);
        NegRiskOperator op2 = new NegRiskOperator(address(nr));
        vm.prank(rando);
        vm.expectRevert(IAuthEE.NotAdmin.selector);
        op2.setOracle(rando);
    }
}
