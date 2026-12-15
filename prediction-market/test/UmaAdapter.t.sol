// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

import {Base} from "./Base.sol";
import {MockUSDC} from "../src/MockUSDC.sol";
import {UmaCtfAdapter} from "../vendor/uma-ctf-adapter/src/UmaCtfAdapter.sol";
import {QuestionData} from "../vendor/uma-ctf-adapter/src/interfaces/IUmaCtfAdapter.sol";
import {IFinder} from "../vendor/uma-ctf-adapter/src/interfaces/IFinder.sol";
import {IAddressWhitelist} from "../vendor/uma-ctf-adapter/src/interfaces/IAddressWhitelist.sol";
import {IOptimisticOracleV2, Request} from "../vendor/uma-ctf-adapter/src/interfaces/IOptimisticOracleV2.sol";
import {IConditionalTokens} from "../src/IConditionalTokens.sol";

struct Unsigned {
    uint256 rawValue;
}

interface IStore {
    function setFinalFee(address currency, Unsigned memory newFinalFee) external;
}

interface IIdentifierWhitelist {
    function addSupportedIdentifier(bytes32 identifier) external;
}

/// @dev 代替 UMA 的 DVM(投票合约):测试里手动决定"投票有没有出结果、结果是什么"。
contract OracleStub {
    bool public priceExists;
    int256 public price;

    function requestPrice(bytes32, uint256, bytes memory) public {}

    function hasPrice(bytes32, uint256, bytes memory) public view returns (bool) {
        return priceExists;
    }

    function getPrice(bytes32, uint256, bytes memory) public view returns (int256) {
        return price;
    }

    function set(bool exists, int256 p) public {
        priceExists = exists;
        price = p;
    }
}

/// @notice 实验 UMA:用 **真实的 Polymarket UMA CTF Adapter 源码**(vendor/uma-ctf-adapter,0.8.15)
///         + **真实的 UMA OptimisticOracleV2 字节码**(adapter 仓库自带的预编译 artifact)
///         + 真实 Gnosis CTF,跑通 initialize → 提议 → 争议 → 重置 → DVM → resolve → 赎回 的完整链路。
///         唯一的替身是 DVM(OracleStub),因为真实 DVM 要 UMA 持币人投票,单测里无法复现。
contract UmaAdapterTest is Base {
    bytes32 constant IDENTIFIER = "YES_OR_NO_QUERY";
    int256 constant YES = 1 ether;
    int256 constant NO = 0;
    int256 constant UNKNOWN = 0.5 ether;

    uint256 constant REWARD = 100e6; // 100 USDC 奖励
    uint256 constant FINAL_FEE = 1500e6; // OO 的最终费用,也是默认保证金

    address admin = address(0xA11CE);
    address creator = address(0xC0FFEE);
    address proposer = address(0xB0B);
    address disputer = address(0xD15);
    address user = address(0xCAFE);

    MockUSDC usdc;
    IConditionalTokens ctf;
    UmaCtfAdapter adapter;
    IOptimisticOracleV2 oo;
    OracleStub dvm;

    bytes constant Q = "q: title: Will it rain in NYC on Wednesday, description: Will it rain in NYC on Wednesday";
    bytes32 questionId;
    bytes32 conditionId;
    bytes ancillary;

    function setUp() public {
        usdc = new MockUSDC();
        ctf = deployCTF();

        // —— 部署 UMA 的一套真合约 ——
        address store = deployCode("vendor/uma-ctf-adapter/artifacts/Store.json");
        IStore(store).setFinalFee(address(usdc), Unsigned({rawValue: FINAL_FEE}));
        address idWhitelist = deployCode("vendor/uma-ctf-adapter/artifacts/IdentifierWhitelist.json");
        IIdentifierWhitelist(idWhitelist).addSupportedIdentifier(IDENTIFIER);
        address colWhitelist = deployCode("vendor/uma-ctf-adapter/artifacts/AddressWhitelist.json");
        IAddressWhitelist(colWhitelist).addToWhitelist(address(usdc));
        dvm = new OracleStub();
        address finder = deployCode("vendor/uma-ctf-adapter/artifacts/Finder.json");
        // OptimisticOracleV2(liveness=2h, finder, timer=0)
        oo = IOptimisticOracleV2(
            deployCode("vendor/uma-ctf-adapter/artifacts/OptimisticOracleV2.json", abi.encode(uint256(7200), finder, address(0)))
        );
        IFinder(finder).changeImplementationAddress("IdentifierWhitelist", idWhitelist);
        IFinder(finder).changeImplementationAddress("Store", store);
        IFinder(finder).changeImplementationAddress("OptimisticOracleV2", address(oo));
        IFinder(finder).changeImplementationAddress("CollateralWhitelist", colWhitelist);
        IFinder(finder).changeImplementationAddress("Oracle", address(dvm));

        // —— 部署 adapter(部署者自动成为 admin)——
        vm.prank(admin);
        adapter = new UmaCtfAdapter(address(ctf), finder, address(oo));

        // 资金:创建者出奖励、提议者/争议者各自押保证金
        usdc.mint(creator, 1_000_000e6);
        usdc.mint(admin, 1_000_000e6);
        usdc.mint(proposer, 1_000_000e6);
        usdc.mint(disputer, 1_000_000e6);
        vm.prank(creator);
        usdc.approve(address(adapter), type(uint256).max);
        vm.prank(admin);
        usdc.approve(address(adapter), type(uint256).max);
        vm.prank(proposer);
        usdc.approve(address(oo), type(uint256).max);
        vm.prank(disputer);
        usdc.approve(address(oo), type(uint256).max);
    }

    // ---------- 工具 ----------

    function _init(uint256 reward) internal {
        vm.prank(creator);
        questionId = adapter.initialize(Q, address(usdc), reward, 0, 0);
        conditionId = ctf.getConditionId(address(adapter), questionId, 2);
        ancillary = adapter.getQuestion(questionId).ancillaryData;
    }

    function _ts() internal view returns (uint256) {
        return adapter.getQuestion(questionId).requestTimestamp;
    }

    function _propose(int256 price) internal {
        vm.warp(block.timestamp + 10);
        uint256 ts = _ts(); // 先取值:外部调用会消耗掉 prank
        vm.prank(proposer);
        oo.proposePrice(address(adapter), IDENTIFIER, ts, ancillary, price);
    }

    function _dispute() internal {
        vm.warp(block.timestamp + 10);
        uint256 ts = _ts();
        vm.prank(disputer);
        oo.disputePrice(address(adapter), IDENTIFIER, ts, ancillary);
    }

    function _pastLiveness() internal {
        vm.warp(block.timestamp + 7201);
    }

    function _payouts() internal view returns (uint256 yes, uint256 no, uint256 den) {
        yes = ctf.payoutNumerators(conditionId, 0);
        no = ctf.payoutNumerators(conditionId, 1);
        den = ctf.payoutDenominator(conditionId);
    }

    // ---------- 1. 初始化 ----------

    function test_initialize_preparesConditionAndRequestsPrice() public {
        _init(REWARD);
        assertTrue(adapter.isInitialized(questionId));
        assertEq(ctf.getOutcomeSlotCount(conditionId), 2, "CTF condition prepared with 2 outcomes");
        // questionId = keccak256(原问题 + ",initializer:" + 创建者地址小写 hex)
        assertEq(questionId, keccak256(adapter.getQuestion(questionId).ancillaryData));
        // 奖励从创建者流到了 OO(adapter 只是中转)
        assertEq(usdc.balanceOf(creator), 1_000_000e6 - REWARD);
        assertEq(usdc.balanceOf(address(oo)), REWARD);
        // 没人提议前:不可 resolve
        assertFalse(adapter.ready(questionId));
        vm.expectRevert();
        adapter.resolve(questionId);
    }

    function test_initialize_revertsOnUnsupportedTokenAndDuplicate() public {
        MockUSDC other = new MockUSDC();
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSignature("UnsupportedToken()"));
        adapter.initialize(Q, address(other), 0, 0, 0);

        _init(REWARD);
        vm.prank(creator);
        vm.expectRevert(abi.encodeWithSignature("Initialized()"));
        adapter.initialize(Q, address(usdc), REWARD, 0, 0);

        // 不同创建者发同一个问题 → questionId 不同(initializer 被拼进了 ancillaryData)
        vm.prank(admin);
        bytes32 q2 = adapter.initialize(Q, address(usdc), 0, 0, 0);
        assertTrue(q2 != questionId);
    }

    // ---------- 2. 乐观路径:无人争议 ----------

    function test_optimistic_yes_resolvesAndRedeems() public {
        _init(REWARD);
        _propose(YES);
        // liveness 内:还没出结果
        assertFalse(adapter.ready(questionId));
        _pastLiveness();
        assertTrue(adapter.ready(questionId));

        // 坑:getExpectedPayouts 读的是 request.resolvedPrice,而它要到"结算"那一刻才写入。
        // 所以提议 YES、liveness 也过了,只要还没人 settle,它返回的仍是 0 对应的 [0,1](NO)。
        // 想预览结果,应读 request.proposedPrice;getExpectedPayouts 不能当"预测"用。
        Request memory req = oo.getRequest(address(adapter), IDENTIFIER, _ts(), ancillary);
        assertEq(req.proposedPrice, YES, "proposal is YES");
        assertEq(req.resolvedPrice, 0, "but resolvedPrice is not written until settlement");
        uint256[] memory expected = adapter.getExpectedPayouts(questionId);
        assertEq(expected[0], 0, "pre-settlement view still says NO");
        assertEq(expected[1], 1);

        adapter.resolve(questionId); // 任何人都能调;内部 settleAndGetPrice 才写入 resolvedPrice
        (uint256 yes, uint256 no, uint256 den) = _payouts();
        assertEq(yes, 1);
        assertEq(no, 0);
        assertEq(den, 1);

        // 提议者:拿回保证金 + 奖励
        assertEq(usdc.balanceOf(proposer), 1_000_000e6 + REWARD, "proposer earns the reward, bond returned");

        // 之后不能重复 resolve
        vm.expectRevert(abi.encodeWithSignature("Resolved()"));
        adapter.resolve(questionId);
    }

    function test_optimistic_no_and_unknown_payouts() public {
        // NO
        _init(0);
        _propose(NO);
        _pastLiveness();
        adapter.resolve(questionId);
        (uint256 yes, uint256 no,) = _payouts();
        assertEq(yes, 0);
        assertEq(no, 1);
    }

    function test_unknown_price_pays5050() public {
        _init(0);
        _propose(UNKNOWN);
        _pastLiveness();
        adapter.resolve(questionId);
        (uint256 yes, uint256 no, uint256 den) = _payouts();
        assertEq(yes, 1);
        assertEq(no, 1);
        assertEq(den, 2, "[1,1] => each outcome token redeems for half");
    }

    function test_invalidPrice_revertsOnResolve() public {
        _init(0);
        _propose(0.3 ether); // OO 本身接受任意 int256,合法性由 adapter 把关
        _pastLiveness();
        vm.expectRevert(abi.encodeWithSignature("InvalidOOPrice()"));
        adapter.resolve(questionId);
        assertFalse(ctf.payoutDenominator(conditionId) > 0, "CTF must stay unresolved");
    }

    function test_redeem_afterOracleResolution() public {
        _init(0);
        // 用户用 100 USDC 拆出 YES/NO
        usdc.mint(user, 100e6);
        vm.startPrank(user);
        usdc.approve(address(ctf), type(uint256).max);
        ctf.splitPosition(address(usdc), bytes32(0), conditionId, arr(1, 2), 100e6);
        vm.stopPrank();

        _propose(YES);
        _pastLiveness();
        adapter.resolve(questionId);

        vm.prank(user);
        ctf.redeemPositions(address(usdc), bytes32(0), conditionId, arr(1, 2));
        assertEq(usdc.balanceOf(user), 100e6, "holding both sides: full collateral back");
    }

    // ---------- 3. 争议路径 ----------

    function test_firstDispute_resetsQuestionWithNewRequest() public {
        _init(0);
        uint256 ts1 = _ts();
        _propose(YES);
        _dispute(); // 触发 priceDisputed 回调 → adapter 自动 reset

        QuestionData memory q = adapter.getQuestion(questionId);
        assertTrue(q.reset, "reset flag set");
        assertTrue(q.requestTimestamp > ts1, "new request timestamp => a brand new OO request");
        assertFalse(q.refund);
        assertFalse(q.resolved);
        assertFalse(adapter.ready(questionId), "new request has no proposal yet");

        // 第二轮:重新提议并无人争议 → 正常结算
        _propose(NO);
        _pastLiveness();
        adapter.resolve(questionId);
        (uint256 yes, uint256 no,) = _payouts();
        assertEq(yes, 0);
        assertEq(no, 1);
    }

    function test_secondDispute_goesToDvm_andRefundsReward() public {
        _init(REWARD);
        _propose(YES);
        // 争议时 adapter 被回调并 reset:新请求的奖励由 adapter 自己出,所以需要它持有奖励金。
        // 真实部署里 OO 在争议时把奖励退回 requester(= adapter),这里用同一机制,不手动注资。
        _dispute();
        _propose(YES);
        _dispute(); // 第二次争议:不再 reset,打上 refund 标记 → 升级到 DVM

        QuestionData memory q = adapter.getQuestion(questionId);
        assertTrue(q.reset);
        assertTrue(q.refund, "second dispute only marks refund; reward sits on adapter");
        // OO 在每次争议时把奖励退回 requester(= adapter):第一次被 reset 重新发请求时又付了出去,
        // 第二次不再重发,所以奖励就留在 adapter 里,等 resolve 时还给创建者
        assertEq(usdc.balanceOf(address(adapter)), REWARD, "reward parked on the adapter");
        assertFalse(adapter.ready(questionId), "DVM has not voted yet");

        // DVM 投票出结果:NO 赢
        dvm.set(true, NO);
        assertTrue(adapter.ready(questionId));

        uint256 creatorBefore = usdc.balanceOf(creator);
        adapter.resolve(questionId);
        (uint256 yes, uint256 no,) = _payouts();
        assertEq(yes, 0);
        assertEq(no, 1);
        assertEq(usdc.balanceOf(creator), creatorBefore + REWARD, "reward refunded to the question creator");
    }

    function test_dvmIgnorePrice_resetsAgain() public {
        _init(0);
        _propose(YES);
        _dispute();
        _propose(YES);
        _dispute();
        uint256 ts = _ts();

        vm.warp(block.timestamp + 100);
        dvm.set(true, type(int256).min); // DVM 说"这题不成立,忽略"
        adapter.resolve(questionId);

        QuestionData memory q = adapter.getQuestion(questionId);
        assertFalse(q.resolved, "ignore price must NOT resolve the market");
        assertTrue(q.requestTimestamp > ts, "a fresh OO request is sent");
        assertEq(ctf.payoutDenominator(conditionId), 0);
    }

    /// 源码注释说"一个问题只能 reset 一次",但 Ignore 价格的重置路径不检查 reset 标志:
    /// DVM 连续两次返回 Ignore,适配器连续两次重发请求,没有任何次数上限。
    function test_ignorePrice_resetHasNoCap() public {
        _init(0);
        _propose(YES);
        _dispute(); // 第一次 reset(reset=true)
        _propose(YES);
        _dispute(); // 进 DVM

        dvm.set(true, type(int256).min);
        uint256 ts1 = _ts();
        vm.warp(block.timestamp + 100);
        adapter.resolve(questionId); // Ignore → 第 2 次重发
        uint256 ts2 = _ts();
        assertTrue(ts2 > ts1);

        // 新请求同样走完"提议 → 争议 → DVM 返回 Ignore"
        _propose(YES);
        _dispute();
        vm.warp(block.timestamp + 100);
        adapter.resolve(questionId); // Ignore → 第 3 次重发,没有被拒绝
        assertTrue(_ts() > ts2);
        assertFalse(adapter.getQuestion(questionId).resolved);
        assertEq(ctf.payoutDenominator(conditionId), 0, "market never resolves while DVM keeps ignoring");
    }

    function test_priceDisputed_onlyOptimisticOracle() public {
        _init(0);
        vm.expectRevert(abi.encodeWithSignature("NotOptimisticOracle()"));
        adapter.priceDisputed(bytes32(0), 0, ancillary, 0);
    }

    // ---------- 4. 管理员兜底 ----------

    function test_adminOnly() public {
        _init(0);
        vm.expectRevert();
        adapter.flag(questionId);
        vm.expectRevert();
        adapter.pause(questionId);
        vm.expectRevert();
        adapter.resolveManually(questionId, arr(1, 0));
        vm.expectRevert();
        adapter.reset(questionId);
    }

    function test_pause_blocksResolve_unpauseRestores() public {
        _init(0);
        _propose(YES);
        _pastLiveness();
        vm.prank(admin);
        adapter.pause(questionId);
        assertFalse(adapter.ready(questionId));
        vm.expectRevert(abi.encodeWithSignature("Paused()"));
        adapter.resolve(questionId);

        vm.prank(admin);
        adapter.unpause(questionId);
        adapter.resolve(questionId);
        (uint256 yes,,) = _payouts();
        assertEq(yes, 1);
    }

    function test_flag_thenManualResolution_afterSafetyPeriod() public {
        _init(0);
        vm.prank(admin);
        adapter.flag(questionId);
        assertTrue(adapter.isFlagged(questionId));

        // 安全期(1 小时)内不能手动裁决
        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSignature("SafetyPeriodNotPassed()"));
        adapter.resolveManually(questionId, arr(1, 0));

        vm.warp(block.timestamp + 1 hours);
        // 非法 payout([0,0])被拒
        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSignature("InvalidPayouts()"));
        adapter.resolveManually(questionId, arr(0, 0));

        vm.prank(admin);
        adapter.resolveManually(questionId, arr(0, 1));
        (uint256 yes, uint256 no,) = _payouts();
        assertEq(yes, 0);
        assertEq(no, 1);
    }

    function test_unflag_onlyWithinSafetyPeriod() public {
        _init(0);
        vm.startPrank(admin);
        adapter.flag(questionId);
        adapter.unflag(questionId);
        assertFalse(adapter.isFlagged(questionId));

        adapter.flag(questionId);
        vm.warp(block.timestamp + 1 hours + 1);
        vm.expectRevert(abi.encodeWithSignature("SafetyPeriodPassed()"));
        adapter.unflag(questionId);
        vm.stopPrank();
    }

    function test_adminReset_isFailsafe() public {
        _init(0);
        uint256 ts1 = _ts();
        vm.warp(block.timestamp + 50);
        vm.prank(admin);
        adapter.reset(questionId); // 管理员出奖励金(这里 reward=0)
        assertTrue(_ts() > ts1);
    }
}
