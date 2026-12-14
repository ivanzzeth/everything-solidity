// SPDX-License-Identifier: MIT
pragma solidity ^0.8.15;

import {console2 as console} from "forge-std/Test.sol";
import {Base} from "./Base.sol";
import {IConditionalTokens} from "../src/IConditionalTokens.sol";
import {MockUSDC} from "../src/MockUSDC.sol";
import {MockProxyFactory, MockSafeFactory} from "../src/MockFactories.sol";

import {CTFExchange} from "exchange/CTFExchange.sol";
import {Order, Side, SignatureType, OrderStatus} from "exchange/libraries/OrderStructs.sol";

/// @notice Exchange 相关实验共用的环境:真 CTF(0.5.10) + 真 CTFExchange(0.8.15) + mock USDC。
///         思路参考官方 ctf-exchange/src/exchange/test/BaseExchangeTest.sol(同样是 EOA 私钥 + vm.sign 签 EIP-712),
///         但不用它的 Deployer(那个靠 ffi 调 solc 0.5.10,本机跑不了)。
abstract contract ExchangeBase is Base {
    uint256 internal constant U = 1e6; // 1 USDC / 1 份头寸(6 位小数)

    IConditionalTokens internal ctf;
    MockUSDC internal usdc;
    CTFExchange internal exchange;
    MockProxyFactory internal proxyFactory;
    MockSafeFactory internal safeFactory;

    // 测试私钥:纯粹是 vm.addr(固定数字) 的派生,仅限测试,不对应任何真实账户
    uint256 internal constant ALICE_PK = 0xA11CE;
    uint256 internal constant BOB_PK = 0xB0B;
    address internal alice;
    address internal bob;
    address internal admin = makeAddr("admin");
    address internal operator = makeAddr("operator"); // 链下撮合引擎的链上账户,手续费打给它
    address internal minter = makeAddr("minter"); // 只负责"造"头寸再分发给用户

    bytes32 internal constant QID = keccak256("Will BTC close above 100000 USD on 2026-12-31 (UTC)?");
    bytes32 internal conditionId;
    uint256 internal tokenA; // Yes  = 槽0 = indexSet 1(手册里的 A)
    uint256 internal tokenB; // No   = 槽1 = indexSet 2(手册里的 A')

    uint256 internal saltCounter;

    function setUp() public virtual {
        alice = vm.addr(ALICE_PK);
        bob = vm.addr(BOB_PK);
        vm.label(alice, "alice");
        vm.label(bob, "bob");
        vm.label(operator, "operator");

        ctf = deployCTF();
        usdc = new MockUSDC();
        proxyFactory = new MockProxyFactory(makeAddr("proxyImplementation"));
        safeFactory = new MockSafeFactory(makeAddr("safeMasterCopy"));

        ctf.prepareCondition(ORACLE, QID, 2);
        conditionId = ctf.getConditionId(ORACLE, QID, 2);
        tokenA = ctf.getPositionId(address(usdc), ctf.getCollectionId(bytes32(0), conditionId, 1));
        tokenB = ctf.getPositionId(address(usdc), ctf.getCollectionId(bytes32(0), conditionId, 2));

        vm.startPrank(admin);
        exchange = new CTFExchange(address(usdc), address(ctf), address(proxyFactory), address(safeFactory));
        exchange.registerToken(tokenA, tokenB, conditionId);
        exchange.addOperator(operator);
        vm.stopPrank();

        vm.label(address(exchange), "CTFExchange");
        vm.label(address(ctf), "CTF");
        vm.label(address(usdc), "mUSDC");
    }

    // ------------------------- 资金准备 -------------------------
    /// 给 user 发 usdc 并授权给 exchange;同时让 user 授权 exchange 搬他的 1155 头寸
    function _approveExchange(address user) internal {
        vm.startPrank(user);
        usdc.approve(address(exchange), type(uint256).max);
        ctf.setApprovalForAll(address(exchange), true);
        vm.stopPrank();
    }

    function _giveUSDC(address user, uint256 amount) internal {
        usdc.mint(user, amount);
        _approveExchange(user);
    }

    /// 给 user 发 amount 份 tokenId(A 或 A'):minter 先 split 出一对,把需要的那个转给 user,另一个留在 minter
    function _giveTokens(address user, uint256 tokenId, uint256 amount) internal {
        usdc.mint(minter, amount);
        vm.startPrank(minter);
        usdc.approve(address(ctf), amount);
        ctf.splitPosition(address(usdc), bytes32(0), conditionId, arr(1, 2), amount);
        ctf.safeTransferFrom(minter, user, tokenId, amount, "");
        vm.stopPrank();
        _approveExchange(user);
    }

    // ------------------------- 订单构造与签名 -------------------------
    function _mkOrder(address maker, uint256 tokenId, Side side, uint256 makerAmount, uint256 takerAmount)
        internal
        returns (Order memory o)
    {
        o = Order({
            salt: ++saltCounter,
            maker: maker,
            signer: maker,
            taker: address(0),
            tokenId: tokenId,
            makerAmount: makerAmount,
            takerAmount: takerAmount,
            expiration: 0,
            nonce: 0,
            feeRateBps: 0,
            side: side,
            signatureType: SignatureType.EOA,
            signature: ""
        });
    }

    function _sign(uint256 pk, Order memory o) internal view returns (Order memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, exchange.hashOrder(o));
        o.signature = abi.encodePacked(r, s, v);
        return o;
    }

    /// 买单:用 usdcIn(USDC)买 tokens 份头寸  => makerAmount=usdcIn, takerAmount=tokens
    function _buy(uint256 pk, uint256 tokenId, uint256 usdcIn, uint256 tokens, uint256 feeBps)
        internal
        returns (Order memory o)
    {
        o = _mkOrder(vm.addr(pk), tokenId, Side.BUY, usdcIn, tokens);
        o.feeRateBps = feeBps;
        _sign(pk, o);
    }

    /// 卖单:卖 tokens 份头寸换 usdcOut(USDC) => makerAmount=tokens, takerAmount=usdcOut
    function _sell(uint256 pk, uint256 tokenId, uint256 tokens, uint256 usdcOut, uint256 feeBps)
        internal
        returns (Order memory o)
    {
        o = _mkOrder(vm.addr(pk), tokenId, Side.SELL, tokens, usdcOut);
        o.feeRateBps = feeBps;
        _sign(pk, o);
    }

    function _makers(Order memory a) internal pure returns (Order[] memory r) {
        r = new Order[](1);
        r[0] = a;
    }

    function _fills(uint256 a) internal pure returns (uint256[] memory r) {
        r = new uint256[](1);
        r[0] = a;
    }

    /// 运营方提交撮合:taker 是"主动单",makers 是"被动单",金额都以各自 makerAmount 的口径(= 该单付出的资产)
    function _match(Order memory taker, Order memory maker0, uint256 takerFill, uint256 makerFill) internal {
        vm.prank(operator);
        exchange.matchOrders(taker, _makers(maker0), takerFill, _fills(makerFill));
    }

    // ------------------------- 断言与打印 -------------------------
    function _assertExchangeEmpty() internal view {
        assertEq(usdc.balanceOf(address(exchange)), 0, "exchange holds no USDC");
        assertEq(ctf.balanceOf(address(exchange), tokenA), 0, "exchange holds no A");
        assertEq(ctf.balanceOf(address(exchange), tokenB), 0, "exchange holds no A'");
    }

    /// 抵押品守恒口径:所有"参与者 + exchange + CTF 合约"持有的 USDC 之和
    function _usdcTotal() internal view returns (uint256) {
        return usdc.balanceOf(alice) + usdc.balanceOf(bob) + usdc.balanceOf(operator) + usdc.balanceOf(address(exchange))
            + usdc.balanceOf(address(ctf));
    }

    /// 把 6 位小数整数转成 "40.000000" 这种人读格式
    function f6(uint256 x) internal pure returns (string memory) {
        string memory frac = vm.toString(x % 1e6);
        while (bytes(frac).length < 6) frac = string.concat("0", frac);
        return string.concat(vm.toString(x / 1e6), ".", frac);
    }

    function _logBal(string memory label, address who) internal view {
        console.log(
            string.concat(
                label,
                ": USDC=",
                f6(usdc.balanceOf(who)),
                "  A=",
                f6(ctf.balanceOf(who, tokenA)),
                "  A'=",
                f6(ctf.balanceOf(who, tokenB))
            )
        );
    }

    function _logAll(string memory title) internal view {
        console.log(title);
        _logBal("  alice   ", alice);
        _logBal("  bob     ", bob);
        _logBal("  operator", operator);
        _logBal("  exchange", address(exchange));
        console.log(string.concat(unicode"  CTF 合约持有 USDC=", f6(usdc.balanceOf(address(ctf)))));
    }
}
