// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

import {console2 as console} from "forge-std/Test.sol";
import {Base} from "./Base.sol";
import {IConditionalTokens} from "../src/IConditionalTokens.sol";
import {MockUSDC} from "../src/MockUSDC.sol";

/// @title 实验 1:真实 ConditionalTokens(solc 0.5.10 字节码)
/// @notice 对应手册《02 ConditionalTokens 框架》§4 带数字走一遍。
///         测试里的"期望值"全部取自手册里的 Python 验算(pycryptodome + 纯 Python alt_bn128),
///         链上实测与之一致才算对上。
contract CTFTest is Base {
    IConditionalTokens ctf;
    MockUSDC usdc;
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    // ---- 手册 §4.1 的固定输入 ----
    bytes32 constant QID_BTC = keccak256("Will BTC close above 100000 USD on 2026-12-31 (UTC)?");
    bytes32 constant QID_ETH = keccak256("Will ETH close above 5000 USD on 2026-12-31 (UTC)?");

    // ---- 手册 Python 的输出(逐项对照) ----
    bytes32 constant PY_QID_BTC = 0x0a1601da7e23582220259f848224b0b08597d70746ba6956b8cbdf0b45c13a92;
    bytes32 constant PY_COND = 0x34c87ef0559ed3e2a54f2372201196f7f80b430f78bbf9eb6a247726c7ef229b;
    bytes32 constant PY_COLL_YES = 0x0f7088d51b05cafd371c99bf287e5955c5f1c4c359b20b9b2575a05fc3467cf4;
    bytes32 constant PY_COLL_NO = 0x1e262d3e1f0a94055c3cd82d3d40253e8982158bc5841f68dc5823478d056637;
    uint256 constant PY_POS_YES = 0xd776dc53ce64ace9c117dda7b43c1aa218e87262cc8bd9b93f3fc17c30cbdd9c;
    uint256 constant PY_POS_NO = 0x0bda319e877d7794c722b6bc9ff43302bc6b5cda1bb365486415566beef52588;
    bytes32 constant PY_COLL_NESTED = 0x19317c9d40be51b8822edc5a1db7cdc888baf768bfe2a5ed8a4f39f2858fad8b;
    uint256 constant PY_POS_NESTED = 0x825a919260c362d07a9444acb2dab8e23ee5552282a3a1cb88700ad88a63f33f;
    // 官方 developer-guide.rst 的已知向量:condition 0x67eb23e8... 的 (A|B)(indexSet=3)
    bytes32 constant DOC_COND = 0x67eb23e8932765c1d7a094838c928476df8c50d1d3898f278ef1fb2a62afab63;
    bytes32 constant DOC_COLL_AB = 0x229b067e142fce0aea84afb935095c6ecbea8647b8a013e795cc0ced3210a3d5;

    uint256 constant U = 1e6; // 1 USDC

    function setUp() public {
        ctf = deployCTF();
        usdc = new MockUSDC();
        // 部署的是 solc 0.5.10 编译的真实字节码(runtime 14771 字节,见 scripts/build-ctf.mjs 的输出)
        assertGt(address(ctf).code.length, 0);
    }

    // ------------------------------------------------------------------
    // 1) 三个 ID:conditionId / collectionId / positionId
    // ------------------------------------------------------------------
    function test_ids_matchManualPython() public {
        console.log(unicode"== 输入(写死) ==");
        console.log("oracle        :", ORACLE);
        console.log("collateral    :", USDC_E);
        console.log("outcomeSlots  : 2");
        console.log("questionId    :");
        console.logBytes32(QID_BTC);
        assertEq(QID_BTC, PY_QID_BTC, "questionId = keccak256(question string)");

        ctf.prepareCondition(ORACLE, QID_BTC, 2);
        bytes32 cond = ctf.getConditionId(ORACLE, QID_BTC, 2);
        assertEq(cond, PY_COND, "conditionId");
        assertEq(cond, keccak256(abi.encodePacked(ORACLE, QID_BTC, uint256(2))), "conditionId = keccak(oracle,qid,n)");
        assertEq(ctf.getOutcomeSlotCount(cond), 2);

        bytes32 cYes = ctf.getCollectionId(bytes32(0), cond, 1); // Yes = 槽0 = indexSet 1
        bytes32 cNo = ctf.getCollectionId(bytes32(0), cond, 2); // No  = 槽1 = indexSet 2
        uint256 pYes = ctf.getPositionId(USDC_E, cYes);
        uint256 pNo = ctf.getPositionId(USDC_E, cNo);

        console.log(unicode"== 输出 ==");
        console.log("conditionId:");
        console.logBytes32(cond);
        console.log("collection(Yes,1):");
        console.logBytes32(cYes);
        console.log("collection(No ,2):");
        console.logBytes32(cNo);
        console.log("positionId(Yes) ="); console.logBytes32(bytes32(pYes));
        console.log("positionId(No ) ="); console.logBytes32(bytes32(pNo));

        assertEq(cYes, PY_COLL_YES, "collection(Yes)");
        assertEq(cNo, PY_COLL_NO, "collection(No)");
        assertEq(pYes, PY_POS_YES, "positionId(Yes)");
        assertEq(pNo, PY_POS_NO, "positionId(No)");
        // positionId = keccak(collateral, collectionId)
        assertEq(pYes, uint256(keccak256(abi.encodePacked(USDC_E, cYes))));
    }

    /// 官方文档里的已知向量:证明链上椭圆曲线实现与 Python 复刻、与官方文档三方一致
    function test_collectionId_officialDocVector() public view {
        bytes32 ab = ctf.getCollectionId(bytes32(0), DOC_COND, 3);
        console.log("(A|B) collectionId:");
        console.logBytes32(ab);
        assertEq(ab, DOC_COLL_AB);
    }

    /// 手册 §4.2:嵌套且顺序无关(先拆哪个,collectionId 相同)
    function test_nested_collectionId_orderIndependent() public {
        ctf.prepareCondition(ORACLE, QID_BTC, 2);
        ctf.prepareCondition(ORACLE, QID_ETH, 2);
        bytes32 c1 = ctf.getConditionId(ORACLE, QID_BTC, 2);
        bytes32 c2 = ctf.getConditionId(ORACLE, QID_ETH, 2);

        bytes32 yes1 = ctf.getCollectionId(bytes32(0), c1, 1);
        bytes32 yes2 = ctf.getCollectionId(bytes32(0), c2, 1);
        bytes32 firstBtc = ctf.getCollectionId(yes1, c2, 1); // 先 BTC 后 ETH
        bytes32 firstEth = ctf.getCollectionId(yes2, c1, 1); // 先 ETH 后 BTC
        uint256 pos = ctf.getPositionId(USDC_E, firstBtc);

        console.log(unicode"Yes1&Yes2 先1后2:");
        console.logBytes32(firstBtc);
        console.log(unicode"Yes1&Yes2 先2后1:");
        console.logBytes32(firstEth);
        console.log(unicode"相等:", firstBtc == firstEth);
        console.log("positionId(Yes1&Yes2) ="); console.logBytes32(bytes32(pos));

        assertEq(firstBtc, firstEth, "order independent");
        assertEq(firstBtc, PY_COLL_NESTED, "matches Python");
        assertEq(pos, PY_POS_NESTED, "positionId matches Python");
    }

    /// 嵌套的"真金白银"版:两条路径拆出的 Yes1&Yes2 是同一种 ERC-1155(同 tokenId,可互换)
    function test_nested_split_bothPathsSameToken() public {
        ctf.prepareCondition(ORACLE, QID_BTC, 2);
        ctf.prepareCondition(ORACLE, QID_ETH, 2);
        bytes32 c1 = ctf.getConditionId(ORACLE, QID_BTC, 2);
        bytes32 c2 = ctf.getConditionId(ORACLE, QID_ETH, 2);
        bytes32 yes1 = ctf.getCollectionId(bytes32(0), c1, 1);
        bytes32 yes2 = ctf.getCollectionId(bytes32(0), c2, 1);
        bytes32 both = ctf.getCollectionId(yes1, c2, 1);
        uint256 posBoth = ctf.getPositionId(address(usdc), both);

        usdc.mint(alice, 200 * U);
        vm.startPrank(alice);
        usdc.approve(address(ctf), type(uint256).max);
        // 路径 A:100 USDC -> 拆 BTC -> 拆(Yes1)成 ETH 的 Yes/No
        ctf.splitPosition(address(usdc), bytes32(0), c1, arr(1, 2), 100 * U);
        ctf.splitPosition(address(usdc), yes1, c2, arr(1, 2), 100 * U);
        // 路径 B:100 USDC -> 拆 ETH -> 拆(Yes2)成 BTC 的 Yes/No
        ctf.splitPosition(address(usdc), bytes32(0), c2, arr(1, 2), 100 * U);
        ctf.splitPosition(address(usdc), yes2, c1, arr(1, 2), 100 * U);
        vm.stopPrank();

        console.log(unicode"Alice 持有 Yes1&Yes2 份数(两条路径合并):", ctf.balanceOf(alice, posBoth));
        assertEq(ctf.balanceOf(alice, posBoth), 200 * U, unicode"两条路径铸出的是同一 tokenId");
        assertEq(usdc.balanceOf(address(ctf)), 200 * U, unicode"抵押品 200 USDC 全在 CTF 里");
    }

    // ------------------------------------------------------------------
    // 2) split / merge
    // ------------------------------------------------------------------
    function test_split_merge_1usdc() public {
        ctf.prepareCondition(ORACLE, QID_BTC, 2);
        bytes32 cond = ctf.getConditionId(ORACLE, QID_BTC, 2);
        uint256 pYes = ctf.getPositionId(address(usdc), ctf.getCollectionId(bytes32(0), cond, 1));
        uint256 pNo = ctf.getPositionId(address(usdc), ctf.getCollectionId(bytes32(0), cond, 2));
        console.log(unicode"(mockUSDC 抵押) positionId(Yes) ="); console.logBytes32(bytes32(pYes));
        console.log(unicode"(mockUSDC 抵押) positionId(No ) ="); console.logBytes32(bytes32(pNo));
        assertTrue(pYes != PY_POS_YES, unicode"抵押品不同 => positionId 不同(positionId 含抵押品地址)");

        usdc.mint(alice, 1 * U);
        vm.startPrank(alice);
        usdc.approve(address(ctf), type(uint256).max);

        ctf.splitPosition(address(usdc), bytes32(0), cond, arr(1, 2), 1 * U);
        console.log(unicode"split 1 USDC 后: Yes=%s No=%s USDC=%s", ctf.balanceOf(alice, pYes), ctf.balanceOf(alice, pNo), usdc.balanceOf(alice));
        console.log(unicode"CTF 合约持有 USDC:", usdc.balanceOf(address(ctf)));
        assertEq(ctf.balanceOf(alice, pYes), 1 * U);
        assertEq(ctf.balanceOf(alice, pNo), 1 * U);
        assertEq(usdc.balanceOf(alice), 0);
        assertEq(usdc.balanceOf(address(ctf)), 1 * U);

        ctf.mergePositions(address(usdc), bytes32(0), cond, arr(1, 2), 1 * U);
        console.log(unicode"merge 后: Yes=%s No=%s USDC=%s", ctf.balanceOf(alice, pYes), ctf.balanceOf(alice, pNo), usdc.balanceOf(alice));
        assertEq(ctf.balanceOf(alice, pYes), 0);
        assertEq(ctf.balanceOf(alice, pNo), 0);
        assertEq(usdc.balanceOf(alice), 1 * U);
        assertEq(usdc.balanceOf(address(ctf)), 0);
        vm.stopPrank();
    }

    /// merge 不依赖 oracle:结算之后,持有完整集的人仍可 merge 取回抵押
    function test_merge_worksAfterResolution() public {
        ctf.prepareCondition(ORACLE, QID_BTC, 2);
        bytes32 cond = ctf.getConditionId(ORACLE, QID_BTC, 2);
        usdc.mint(alice, 10 * U);
        vm.startPrank(alice);
        usdc.approve(address(ctf), type(uint256).max);
        ctf.splitPosition(address(usdc), bytes32(0), cond, arr(1, 2), 10 * U);
        vm.stopPrank();
        vm.prank(ORACLE);
        ctf.reportPayouts(QID_BTC, arr(1, 0));
        vm.prank(alice);
        ctf.mergePositions(address(usdc), bytes32(0), cond, arr(1, 2), 10 * U);
        assertEq(usdc.balanceOf(alice), 10 * U, unicode"结算后 merge 仍可取回全部抵押");
    }

    // ------------------------------------------------------------------
    // 3) reportPayouts + redeemPositions 的赎回算术
    // ------------------------------------------------------------------
    /// 开一个 n 槽条件,alice 拆 amount,oracle 报 payouts,逐槽赎回,返回各槽拿到的抵押品
    function _redeemEach(bytes32 qid, uint256[] memory payouts, uint256 amount) internal returns (uint256[] memory got) {
        uint256 n = payouts.length;
        ctf.prepareCondition(ORACLE, qid, n);
        bytes32 cond = ctf.getConditionId(ORACLE, qid, n);
        uint256[] memory full = new uint256[](n);
        for (uint256 i; i < n; i++) full[i] = 1 << i;

        usdc.mint(alice, amount);
        vm.startPrank(alice);
        usdc.approve(address(ctf), type(uint256).max);
        ctf.splitPosition(address(usdc), bytes32(0), cond, full, amount);
        vm.stopPrank();

        vm.prank(ORACLE);
        ctf.reportPayouts(qid, payouts);

        got = new uint256[](n);
        for (uint256 i; i < n; i++) {
            uint256 before = usdc.balanceOf(alice);
            vm.prank(alice);
            ctf.redeemPositions(address(usdc), bytes32(0), cond, arr(1 << i));
            got[i] = usdc.balanceOf(alice) - before;
        }
    }

    function test_redeem_equalSplit_1_1() public {
        uint256[] memory got = _redeemEach("p11", arr(1, 1), 100 * U);
        console.log(unicode"[1,1] 持100 Yes -> %s ; 持100 No -> %s (单位 1e-6 USDC)", got[0], got[1]);
        assertEq(got[0], 50 * U);
        assertEq(got[1], 50 * U);
    }

    function test_redeem_partial_3_1() public {
        uint256[] memory got = _redeemEach("p31", arr(3, 1), 100 * U);
        console.log(unicode"[3,1] 持100 Yes -> %s ; 持100 No -> %s", got[0], got[1]);
        assertEq(got[0], 75 * U);
        assertEq(got[1], 25 * U);
    }

    function test_redeem_winnerTakesAll() public {
        uint256[] memory a = _redeemEach("p10", arr(1, 0), 100 * U);
        console.log("[1,0] Yes -> %s ; No -> %s", a[0], a[1]);
        assertEq(a[0], 100 * U);
        assertEq(a[1], 0);
        uint256[] memory b = _redeemEach("p01", arr(0, 1), 100 * U);
        console.log("[0,1] Yes -> %s ; No -> %s", b[0], b[1]);
        assertEq(b[0], 0);
        assertEq(b[1], 100 * U);
    }

    /// 三结果 [1,1,1]:持 100 份得 100*1/3 向下取整。手册写"得 33"(以整数 100 份计);
    /// 这里同时给出两种精度:100 份原始单位 -> 33;100 USDC(1e8 原始单位) -> 33_333_333
    function test_redeem_threeOutcomes_1_1_1() public {
        uint256[] memory raw = _redeemEach("p111raw", arr(1, 1, 1), 100);
        console.log(unicode"[1,1,1] 持 100 个原始单位 -> %s (手册: 33,向下取整)", raw[0]);
        assertEq(raw[0], 33);

        uint256[] memory full = _redeemEach("p111usdc", arr(1, 1, 1), 100 * U);
        console.log(unicode"[1,1,1] 持 100 USDC (1e8 单位) -> %s (= 33.333333 USDC)", full[0]);
        assertEq(full[0], 33_333_333);
        // 三份加起来 99_999_999:1 个单位的"灰尘"留在合约里
        uint256 dust = 100 * U - (full[0] + full[1] + full[2]);
        console.log(unicode"灰尘(留在 CTF 合约里):", dust);
        assertEq(dust, 1);
    }

    /// 手册 §4.4 多结果:先拆 [3,4] 再拆 [1,2](分支 ③:只切子集)
    function test_multiOutcome_partitionThenSplitSubset() public {
        bytes32 qid = "multi";
        ctf.prepareCondition(ORACLE, qid, 3);
        bytes32 cond = ctf.getConditionId(ORACLE, qid, 3);
        uint256 pAB = ctf.getPositionId(address(usdc), ctf.getCollectionId(bytes32(0), cond, 3));
        uint256 pA = ctf.getPositionId(address(usdc), ctf.getCollectionId(bytes32(0), cond, 1));
        uint256 pB = ctf.getPositionId(address(usdc), ctf.getCollectionId(bytes32(0), cond, 2));
        uint256 pC = ctf.getPositionId(address(usdc), ctf.getCollectionId(bytes32(0), cond, 4));

        usdc.mint(alice, 100);
        vm.startPrank(alice);
        usdc.approve(address(ctf), type(uint256).max);
        // 第一步:split(parent=0, [3,4]) -> (A|B) 与 (C)
        ctf.splitPosition(address(usdc), bytes32(0), cond, arr(3, 4), 100);
        assertEq(ctf.balanceOf(alice, pAB), 100);
        assertEq(ctf.balanceOf(alice, pC), 100);
        // 第二步:split(parent=0, [1,2]) -> freeIndexSet=0b100 != 0 -> 分支③:烧 (A|B),铸 A 与 B
        ctf.splitPosition(address(usdc), bytes32(0), cond, arr(1, 2), 100);
        console.log(unicode"第二步后: (A|B)=%s A=%s B=%s", ctf.balanceOf(alice, pAB), ctf.balanceOf(alice, pA), ctf.balanceOf(alice, pB));
        console.log(unicode"          C=%s  CTF 里抵押仍是 %s", ctf.balanceOf(alice, pC), usdc.balanceOf(address(ctf)));
        assertEq(ctf.balanceOf(alice, pAB), 0, unicode"(A|B) 被烧掉");
        assertEq(ctf.balanceOf(alice, pA), 100);
        assertEq(ctf.balanceOf(alice, pB), 100);
        assertEq(usdc.balanceOf(address(ctf)), 100, unicode"分支③不动抵押品");
        vm.stopPrank();

        // oracle 报 [1,1,0](A、B 并列):持 100 A 得 50,持 100 B 得 50,C 得 0
        vm.prank(ORACLE);
        ctf.reportPayouts(qid, arr(1, 1, 0));
        uint256 b0 = usdc.balanceOf(alice);
        vm.prank(alice);
        ctf.redeemPositions(address(usdc), bytes32(0), cond, arr(1));
        assertEq(usdc.balanceOf(alice) - b0, 50, unicode"[1,1,0] 持 100 A -> 50");
        console.log(unicode"[1,1,0] 持 100 A -> 50");
    }

    /// 手册 §4.4 [1,0,0]:持 100 (A|B) 赎回 100,持 100 (C) 赎回 0
    function test_multiOutcome_redeemCompositeSlot() public {
        bytes32 qid = "multi2";
        ctf.prepareCondition(ORACLE, qid, 3);
        bytes32 cond = ctf.getConditionId(ORACLE, qid, 3);
        usdc.mint(alice, 100);
        vm.startPrank(alice);
        usdc.approve(address(ctf), type(uint256).max);
        ctf.splitPosition(address(usdc), bytes32(0), cond, arr(3, 4), 100);
        vm.stopPrank();
        vm.prank(ORACLE);
        ctf.reportPayouts(qid, arr(1, 0, 0));
        uint256 b0 = usdc.balanceOf(alice);
        vm.startPrank(alice);
        ctf.redeemPositions(address(usdc), bytes32(0), cond, arr(3));
        assertEq(usdc.balanceOf(alice) - b0, 100, unicode"[1,0,0] 持 100 (A|B) -> 100");
        b0 = usdc.balanceOf(alice);
        ctf.redeemPositions(address(usdc), bytes32(0), cond, arr(4));
        assertEq(usdc.balanceOf(alice) - b0, 0, unicode"[1,0,0] 持 100 (C) -> 0");
        vm.stopPrank();
        console.log("[1,0,0] (A|B)->100, (C)->0");
    }

    // ------------------------------------------------------------------
    // 4) 负面用例
    // ------------------------------------------------------------------
    function _prepBinary() internal returns (bytes32 cond) {
        ctf.prepareCondition(ORACLE, QID_BTC, 2);
        cond = ctf.getConditionId(ORACLE, QID_BTC, 2);
        usdc.mint(alice, 10 * U);
        vm.prank(alice);
        usdc.approve(address(ctf), type(uint256).max);
    }

    function test_revert_singletonPartition() public {
        bytes32 cond = _prepBinary();
        vm.prank(alice);
        vm.expectRevert(bytes("got empty or singleton partition"));
        ctf.splitPosition(address(usdc), bytes32(0), cond, arr(1), 1 * U); // 手册 §8:旧笔记说"什么也不发生",实为 revert
        console.log("partition=[1] -> revert 'got empty or singleton partition'");
    }

    function test_revert_overlappingPartition() public {
        bytes32 cond = _prepBinary();
        vm.prank(alice);
        vm.expectRevert(bytes("partition not disjoint"));
        ctf.splitPosition(address(usdc), bytes32(0), cond, arr(1, 1), 1 * U);
        console.log("partition=[1,1] -> revert 'partition not disjoint'");
    }

    function test_revert_indexSetOutOfRange() public {
        bytes32 cond = _prepBinary();
        // 二元条件 fullIndexSet=3:indexSet 必须在 (0,3);4 越界、0 非法、3(全集)也非法
        vm.prank(alice);
        vm.expectRevert(bytes("got invalid index set"));
        ctf.splitPosition(address(usdc), bytes32(0), cond, arr(1, 4), 1 * U);
        vm.prank(alice);
        vm.expectRevert(bytes("got invalid index set"));
        ctf.splitPosition(address(usdc), bytes32(0), cond, arr(0, 1), 1 * U);
        vm.prank(alice);
        vm.expectRevert(bytes("got invalid index set"));
        ctf.splitPosition(address(usdc), bytes32(0), cond, arr(3, 1), 1 * U);
        console.log(unicode"indexSet 越界/0/全集 -> revert 'got invalid index set'");
    }

    /// "partition 不是子集":三结果里 (A|B) 已被 [1,2] 用掉后,再拆 [2,4] 里的 2 与 [1,..] 重叠
    function test_revert_partitionNotSubsetOfFree() public {
        bytes32 qid = "sub";
        ctf.prepareCondition(ORACLE, qid, 3);
        bytes32 cond = ctf.getConditionId(ORACLE, qid, 3);
        usdc.mint(alice, 100);
        vm.startPrank(alice);
        usdc.approve(address(ctf), type(uint256).max);
        // [3,3] 重叠:第二个 3 & freeIndexSet(已去掉 3)= 0 != 3
        vm.expectRevert(bytes("partition not disjoint"));
        ctf.splitPosition(address(usdc), bytes32(0), cond, arr(3, 3), 10);
        // [1,3] 重叠(1 是 3 的子集位)
        vm.expectRevert(bytes("partition not disjoint"));
        ctf.splitPosition(address(usdc), bytes32(0), cond, arr(1, 3), 10);
        vm.stopPrank();
    }

    /// 合法但没有对应头寸:只切子集(分支③)却没持有被切的头寸 -> 烧不出来,revert(0.5 里是 SafeMath 减法)
    function test_revert_splitSubsetWithoutParentPosition() public {
        bytes32 qid = "noparent";
        ctf.prepareCondition(ORACLE, qid, 3);
        bytes32 cond = ctf.getConditionId(ORACLE, qid, 3);
        vm.prank(alice);
        vm.expectRevert(); // 余额不足,具体消息以合约为准
        ctf.splitPosition(address(usdc), bytes32(0), cond, arr(1, 2), 10);
        console.log(unicode"无 (A|B) 却拆 [1,2] -> revert(余额不足)");
    }

    function test_revert_onlyOracleCanReport_andOnlyOnce() public {
        bytes32 cond = _prepBinary();
        cond; // silence
        // 非 oracle 调用:conditionId 用 msg.sender 重算 => "condition not prepared or found"
        vm.prank(alice);
        vm.expectRevert(bytes("condition not prepared or found"));
        ctf.reportPayouts(QID_BTC, arr(1, 0));
        // oracle 报一次
        vm.prank(ORACLE);
        ctf.reportPayouts(QID_BTC, arr(1, 0));
        // 再报:分母已设置
        vm.prank(ORACLE);
        vm.expectRevert(bytes("payout denominator already set"));
        ctf.reportPayouts(QID_BTC, arr(0, 1));
        // 全 0 报告非法(换个未结算的条件)
        ctf.prepareCondition(ORACLE, QID_ETH, 2);
        vm.prank(ORACLE);
        vm.expectRevert(bytes("payout is all zeroes"));
        ctf.reportPayouts(QID_ETH, arr(0, 0));
    }

    function test_revert_redeemBeforeReport_andDoublePrepare() public {
        bytes32 cond = _prepBinary();
        vm.prank(alice);
        vm.expectRevert(bytes("result for condition not received yet"));
        ctf.redeemPositions(address(usdc), bytes32(0), cond, arr(1));
        vm.expectRevert(bytes("condition already prepared"));
        ctf.prepareCondition(ORACLE, QID_BTC, 2);
        vm.expectRevert(bytes("there should be more than one outcome slot"));
        ctf.prepareCondition(ORACLE, QID_ETH, 1);
    }

    /// 手册 §6 第 6 点("槽数上限 256,fullIndexSet=(1<<256)-1 回绕为全 1,可用,但未实测"):这里实测。
    /// 256 槽可以 prepare、可以拆分(用前 128 位 / 后 128 位两个掩码覆盖全集)、可以合并;257 槽被拒。
    function test_256Slots_fullIndexSetWrapsToAllOnes() public {
        bytes32 qid = "slots256";
        vm.expectRevert(bytes("too many outcome slots"));
        ctf.prepareCondition(ORACLE, qid, 257);
        ctf.prepareCondition(ORACLE, qid, 256);
        bytes32 cond = ctf.getConditionId(ORACLE, qid, 256);
        assertEq(ctf.getOutcomeSlotCount(cond), 256);

        uint256 low = (uint256(1) << 128) - 1; // 槽 0..127
        uint256 high = type(uint256).max - low; // 槽 128..255
        usdc.mint(alice, 10 * U);
        vm.startPrank(alice);
        usdc.approve(address(ctf), type(uint256).max);
        ctf.splitPosition(address(usdc), bytes32(0), cond, arr(low, high), 10 * U);
        uint256 pLow = ctf.getPositionId(address(usdc), ctf.getCollectionId(bytes32(0), cond, low));
        assertEq(ctf.balanceOf(alice, pLow), 10 * U);
        // indexSet = 全 1 (== fullIndexSet 回绕后的值) 仍被当作"全集"拒绝
        vm.expectRevert(bytes("got invalid index set"));
        ctf.splitPosition(address(usdc), bytes32(0), cond, arr(low, type(uint256).max), 1);
        ctf.mergePositions(address(usdc), bytes32(0), cond, arr(low, high), 10 * U);
        vm.stopPrank();
        assertEq(usdc.balanceOf(alice), 10 * U);
        console.log(unicode"256 槽: prepare / 两段掩码 split / merge 均成功;257 槽 revert 'too many outcome slots'");
    }
}
