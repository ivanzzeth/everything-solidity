// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

import {console2 as console} from "forge-std/Test.sol";
import {Base} from "./Base.sol";
import {IConditionalTokens} from "../src/IConditionalTokens.sol";
import {MockUSDC} from "../src/MockUSDC.sol";
import {MockNoReturnToken} from "../src/MockNoReturnToken.sol";

/// Opinion 版(BNB 主网 0xAD1a38...)的接口:prepareCondition 多一个 collateralToken 参数,并多一个 conditionCollateral 映射
interface IOpinionCTF is IConditionalTokens {
    function prepareCondition(address oracle, bytes32 questionId, uint256 outcomeSlotCount, address collateralToken)
        external;
    function conditionCollateral(bytes32 conditionId) external view returns (address);
}

/// @title 实验 5:Gnosis 原版 vs Opinion 版 ConditionalTokens(同一套 solc 0.5.10 流程编出来)
/// @notice Opinion 版源码在仓库之外(BNB 主网已验证合约,见 README),artifact 需本地生成:
///         `OPINION_CTF_SRC=<导出目录> node scripts/build-ctf.mjs`。没生成时本合约所有测试自动跳过。
contract CTFOpinionVariantTest is Base {
    string constant OPINION_ARTIFACT = "artifacts/ctf/ConditionalTokensOpinion.json";
    uint256 constant U = 1e6;

    IConditionalTokens gn; // Gnosis 原版
    IOpinionCTF op; // Opinion 版
    MockUSDC usdc;
    address alice = makeAddr("alice");
    bytes32 constant QID = keccak256("Will BTC close above 100000 USD on 2026-12-31 (UTC)?");

    function setUp() public {
        vm.skip(!vm.exists(OPINION_ARTIFACT));
        gn = deployCTF();
        op = IOpinionCTF(deployCode(OPINION_ARTIFACT));
        usdc = new MockUSDC();
    }

    function _prepare() internal returns (bytes32 cond) {
        gn.prepareCondition(ORACLE, QID, 2);
        op.prepareCondition(ORACLE, QID, 2, address(usdc));
        cond = gn.getConditionId(ORACLE, QID, 2);
    }

    // ---------------------------------------------------------------
    // 相同:ID 计算(conditionId / collectionId / positionId)
    // ---------------------------------------------------------------
    function test_ids_identical() public {
        bytes32 cond = _prepare();
        assertEq(op.getConditionId(ORACLE, QID, 2), cond, unicode"conditionId 一致(不含抵押品)");
        for (uint256 s = 1; s <= 2; s++) {
            assertEq(op.getCollectionId(bytes32(0), cond, s), gn.getCollectionId(bytes32(0), cond, s), "collectionId");
        }
        bytes32 yes = gn.getCollectionId(bytes32(0), cond, 1);
        assertEq(op.getPositionId(USDC_E, yes), gn.getPositionId(USDC_E, yes), "positionId");
        // 与文档里 Python 验算 / Gnosis 实测是同一个 positionId(Yes)
        assertEq(op.getPositionId(USDC_E, yes), 0xd776dc53ce64ace9c117dda7b43c1aa218e87262cc8bd9b93f3fc17c30cbdd9c);
        // 嵌套
        bytes32 cond2 = gn.getConditionId(ORACLE, keccak256("eth"), 2);
        assertEq(op.getCollectionId(yes, cond2, 1), gn.getCollectionId(yes, cond2, 1), unicode"嵌套 collectionId");
        console.log(unicode"conditionId / collectionId(含嵌套) / positionId:两版逐字节一致");
    }

    // ---------------------------------------------------------------
    // 相同:split / merge / report / redeem 的行为(用标准返回 bool 的 USDC)
    // ---------------------------------------------------------------
    function test_behavior_splitMergeRedeem_identical() public {
        bytes32 cond = _prepare();
        uint256 pYes = gn.getPositionId(address(usdc), gn.getCollectionId(bytes32(0), cond, 1));
        uint256 pNo = gn.getPositionId(address(usdc), gn.getCollectionId(bytes32(0), cond, 2));

        usdc.mint(alice, 400 * U);
        vm.startPrank(alice);
        usdc.approve(address(gn), type(uint256).max);
        usdc.approve(address(op), type(uint256).max);
        gn.splitPosition(address(usdc), bytes32(0), cond, arr(1, 2), 100 * U);
        op.splitPosition(address(usdc), bytes32(0), cond, arr(1, 2), 100 * U);
        assertEq(gn.balanceOf(alice, pYes), op.balanceOf(alice, pYes), unicode"split 后 Yes 余额");
        assertEq(gn.balanceOf(alice, pNo), op.balanceOf(alice, pNo));
        assertEq(usdc.balanceOf(address(gn)), usdc.balanceOf(address(op)), unicode"split 后抵押品");

        gn.mergePositions(address(usdc), bytes32(0), cond, arr(1, 2), 40 * U);
        op.mergePositions(address(usdc), bytes32(0), cond, arr(1, 2), 40 * U);
        assertEq(gn.balanceOf(alice, pYes), op.balanceOf(alice, pYes), unicode"merge 后");
        vm.stopPrank();

        vm.startPrank(ORACLE);
        gn.reportPayouts(QID, arr(3, 1));
        op.reportPayouts(QID, arr(3, 1));
        vm.stopPrank();

        uint256 a0 = usdc.balanceOf(alice);
        vm.startPrank(alice);
        gn.redeemPositions(address(usdc), bytes32(0), cond, arr(1, 2));
        uint256 gotGn = usdc.balanceOf(alice) - a0;
        a0 = usdc.balanceOf(alice);
        op.redeemPositions(address(usdc), bytes32(0), cond, arr(1, 2));
        uint256 gotOp = usdc.balanceOf(alice) - a0;
        vm.stopPrank();
        console.log(unicode"[3,1] 赎回(各持 60 Yes + 60 No):Gnosis 得", gotGn, unicode",Opinion 版得", gotOp);
        assertEq(gotGn, gotOp);
        assertEq(gotGn, 60 * U, "60*3/4 + 60*1/4 = 60");
        assertEq(usdc.balanceOf(address(gn)), usdc.balanceOf(address(op)));
    }

    function test_revert_messages_identical() public {
        bytes32 cond = _prepare();
        usdc.mint(alice, 10 * U);
        vm.startPrank(alice);
        usdc.approve(address(gn), type(uint256).max);
        usdc.approve(address(op), type(uint256).max);
        vm.expectRevert(bytes("got empty or singleton partition"));
        gn.splitPosition(address(usdc), bytes32(0), cond, arr(1), U);
        vm.expectRevert(bytes("got empty or singleton partition"));
        op.splitPosition(address(usdc), bytes32(0), cond, arr(1), U);
        vm.expectRevert(bytes("partition not disjoint"));
        gn.splitPosition(address(usdc), bytes32(0), cond, arr(1, 1), U);
        vm.expectRevert(bytes("partition not disjoint"));
        op.splitPosition(address(usdc), bytes32(0), cond, arr(1, 1), U);
        vm.stopPrank();
    }

    // ---------------------------------------------------------------
    // 不同 1:prepareCondition 签名(选择器)
    // ---------------------------------------------------------------
    function test_diff_prepareConditionSelector() public {
        bytes4 gnSel = bytes4(keccak256("prepareCondition(address,bytes32,uint256)"));
        bytes4 opSel = bytes4(keccak256("prepareCondition(address,bytes32,uint256,address)"));
        console.log(unicode"Gnosis  prepareCondition(address,bytes32,uint256)         选择器:");
        console.logBytes4(gnSel);
        console.log(unicode"Opinion 版 prepareCondition(address,bytes32,uint256,address) 选择器:");
        console.logBytes4(opSel);
        // 用对方的签名调用 => 无 fallback,revert
        (bool ok1,) = address(op).call(abi.encodeWithSelector(gnSel, ORACLE, QID, uint256(2)));
        (bool ok2,) = address(gn).call(abi.encodeWithSelector(opSel, ORACLE, QID, uint256(2), address(usdc)));
        assertFalse(ok1, unicode"Opinion 版不认 3 参 prepareCondition");
        assertFalse(ok2, unicode"Gnosis 不认 4 参 prepareCondition");
    }

    // ---------------------------------------------------------------
    // 不同 2:conditionCollateral 绑定 + "collateral token mismatch"
    // ---------------------------------------------------------------
    function test_diff_collateralBinding() public {
        bytes32 cond = _prepare();
        assertEq(op.conditionCollateral(cond), address(usdc), unicode"条件在 prepare 时绑定抵押品");

        MockUSDC junk = new MockUSDC();
        junk.mint(alice, 10 * U);
        vm.startPrank(alice);
        junk.approve(address(gn), type(uint256).max);
        junk.approve(address(op), type(uint256).max);

        // Gnosis 原版:任何 ERC20 都能拿来 split 同一个条件,铸出的是"另一套"头寸(positionId 含抵押品地址)
        gn.splitPosition(address(junk), bytes32(0), cond, arr(1, 2), 5 * U);
        uint256 junkYes = gn.getPositionId(address(junk), gn.getCollectionId(bytes32(0), cond, 1));
        assertEq(gn.balanceOf(alice, junkYes), 5 * U, unicode"Gnosis:任意抵押品都能 split");

        // Opinion 版:revert
        vm.expectRevert(bytes("collateral token mismatch"));
        op.splitPosition(address(junk), bytes32(0), cond, arr(1, 2), 5 * U);
        vm.stopPrank();
        console.log(unicode"Gnosis: 任意 ERC20 可 split 同一条件;Opinion 版: revert 'collateral token mismatch'");
    }

    // ---------------------------------------------------------------
    // 不同 3:USDT 风格(不返回 bool)的代币
    // ---------------------------------------------------------------
    function test_diff_noReturnToken() public {
        MockNoReturnToken t = new MockNoReturnToken();
        // Gnosis:分别 prepare(无抵押品参数)
        gn.prepareCondition(ORACLE, QID, 2);
        op.prepareCondition(ORACLE, QID, 2, address(t));
        bytes32 cond = gn.getConditionId(ORACLE, QID, 2);
        t.mint(alice, 100 * U);
        vm.startPrank(alice);
        t.approve(address(gn), type(uint256).max);
        t.approve(address(op), type(uint256).max);

        // split:Gnosis 的 require(token.transferFrom()) 对"无返回值"代币 revert;Opinion 版用 SafeTransferLib 成功
        vm.expectRevert();
        gn.splitPosition(address(t), bytes32(0), cond, arr(1, 2), 10 * U);
        op.splitPosition(address(t), bytes32(0), cond, arr(1, 2), 10 * U);
        uint256 pYes = op.getPositionId(address(t), op.getCollectionId(bytes32(0), cond, 1));
        assertEq(op.balanceOf(alice, pYes), 10 * U, unicode"Opinion 版 split 成功");
        console.log(unicode"USDT 风格代币: Gnosis split => revert;Opinion 版 split => 成功");

        // 但Opinion 版 merge 仍是 require(token.transfer()),对无返回值代币 revert => 头寸换不回抵押
        vm.expectRevert();
        op.mergePositions(address(t), bytes32(0), cond, arr(1, 2), 10 * U);
        vm.stopPrank();
        // redeem 同理
        vm.prank(ORACLE);
        op.reportPayouts(QID, arr(1, 0));
        vm.prank(alice);
        vm.expectRevert();
        op.redeemPositions(address(t), bytes32(0), cond, arr(1));
        console.log(unicode"Opinion 版对无返回值代币: split 可以,但 merge / redeem 都 revert(抵押品取不回)");
    }

    // ---------------------------------------------------------------
    // 不同 4:prepareCondition 无权限 => 抢先绑定抵押品
    // ---------------------------------------------------------------
    function test_diff_frontrunPrepareBindsCollateral() public {
        MockUSDC evil = new MockUSDC();
        address mallory = makeAddr("mallory");
        // mallory 抢先以同一 (oracle, questionId, 2) prepare,绑定自己的代币
        vm.prank(mallory);
        op.prepareCondition(ORACLE, QID, 2, address(evil));
        // 合法方再 prepare:条件已存在 => revert
        vm.expectRevert(bytes("condition already prepared"));
        op.prepareCondition(ORACLE, QID, 2, address(usdc));
        bytes32 cond = op.getConditionId(ORACLE, QID, 2);
        assertEq(op.conditionCollateral(cond), address(evil), unicode"该条件被永久绑定到 mallory 的代币");
        // 真 USDC 无法再用于该条件
        usdc.mint(alice, U);
        vm.startPrank(alice);
        usdc.approve(address(op), type(uint256).max);
        vm.expectRevert(bytes("collateral token mismatch"));
        op.splitPosition(address(usdc), bytes32(0), cond, arr(1, 2), U);
        vm.stopPrank();
        console.log(unicode"Opinion 版: prepareCondition 无权限 + 抵押品绑定 => 条件可被抢先占用(需 questionId 不可预测来缓解)");
    }
}
