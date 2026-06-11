// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
import "../src/core/UniswapV2Factory.sol";
import "../src/core/UniswapV2Pair.sol";
import "../src/periphery/WETH9.sol";
import "../src/periphery/UniswapV2Router02.sol";
import "../src/periphery/libraries/UniswapV2Library.sol";

/**
 * @title UniswapV2Test
 * @dev 测试 Uniswap V2 核心功能
 *
 * 测试覆盖：
 * 1. Factory 创建 Pair
 * 2. 添加/移除流动性
 * 3. Token 交换
 * 4. pairFor 地址计算验证
 * 5. init_code_hash 匹配验证
 */
contract UniswapV2Test is Test {
    UniswapV2Factory factory;
    WETH9 weth;
    UniswapV2Router02 router;

    // 测试代币
    MockERC20 tokenA;
    MockERC20 tokenB;

    address alice = address(0x1000);
    address bob = address(0x2000);

    function setUp() public {
        // 部署 WETH9
        weth = new WETH9();
        vm.deal(address(this), 100 ether);
        weth.deposit{value: 10 ether}();

        // 部署 Factory
        factory = new UniswapV2Factory(address(this));

        // 部署 Router
        router = new UniswapV2Router02(address(factory), address(weth));

        // 部署测试代币
        tokenA = new MockERC20("Token A", "TKA", 18);
        tokenB = new MockERC20("Token B", "TKB", 18);

        // 给 alice 和 bob 分发代币
        tokenA.mint(alice, 10000 ether);
        tokenB.mint(alice, 10000 ether);
        tokenA.mint(bob, 10000 ether);
        tokenB.mint(bob, 10000 ether);
    }

    // ============ 测试 1: Factory 创建 Pair ============

    function test_CreatePair() public {
        address pair = factory.createPair(address(tokenA), address(tokenB));
        assertTrue(pair != address(0), "Pair should be created");

        // 验证逆向映射
        address pairReverse = factory.getPair(address(tokenB), address(tokenA));
        assertEq(pair, pairReverse, "Reverse mapping should match");

        // 验证 allPairs
        assertEq(factory.allPairsLength(), 1, "Should have 1 pair");
        assertEq(factory.allPairs(0), pair, "First pair should match");

        // 验证 token0 < token1 排序
        UniswapV2Pair pairContract = UniswapV2Pair(pair);
        if (address(tokenA) < address(tokenB)) {
            assertEq(pairContract.token0(), address(tokenA), "token0 should be tokenA");
            assertEq(pairContract.token1(), address(tokenB), "token1 should be tokenB");
        } else {
            assertEq(pairContract.token0(), address(tokenB), "token0 should be tokenB");
            assertEq(pairContract.token1(), address(tokenA), "token1 should be tokenA");
        }
    }

    // ============ 测试 2: pairFor 地址预计算验证 ============

    function test_PairFor() public {
        // 通过 UniswapV2Library 计算预期地址
        address expectedPair = UniswapV2Library.pairFor(
            address(factory),
            address(tokenA),
            address(tokenB)
        );

        // 实际创建 Pair
        address actualPair = factory.createPair(address(tokenA), address(tokenB));

        // 验证地址匹配
        assertEq(expectedPair, actualPair, "pairFor should predict the correct address");
    }

    // ============ 测试 3: 添加流动性 ============

    function test_AddLiquidity() public {
        // 先创建 Pair
        factory.createPair(address(tokenA), address(tokenB));

        // Alice 添加流动性
        vm.startPrank(alice);
        tokenA.approve(address(router), type(uint256).max);
        tokenB.approve(address(router), type(uint256).max);

        (uint amountA, uint amountB, uint liquidity) = router.addLiquidity(
            address(tokenA),
            address(tokenB),
            100 ether,  // amountADesired
            200 ether,  // amountBDesired
            0,          // amountAMin
            0,          // amountBMin
            alice,      // to
            block.timestamp + 1000
        );
        vm.stopPrank();

        assertTrue(liquidity > 0, "Should mint LP tokens");
        assertTrue(amountA > 0 && amountB > 0, "Should add both tokens");

        // 验证 LP Token 余额
        address pair = factory.getPair(address(tokenA), address(tokenB));
        uint256 lpBalance = UniswapV2Pair(pair).balanceOf(alice);
        assertEq(lpBalance, liquidity, "LP balance should match minted liquidity");
    }

    // ============ 测试 4: Token 交换 ============

    function test_Swap() public {
        // 先添加流动性 (Alice)
        factory.createPair(address(tokenA), address(tokenB));
        vm.startPrank(alice);
        tokenA.approve(address(router), type(uint256).max);
        tokenB.approve(address(router), type(uint256).max);
        router.addLiquidity(
            address(tokenA), address(tokenB),
            100 ether, 200 ether, 0, 0, alice, block.timestamp + 1000
        );
        vm.stopPrank();

        // Bob 交换 tokenA -> tokenB
        uint256 bobBalanceABefore = tokenA.balanceOf(bob);
        uint256 bobBalanceBBefore = tokenB.balanceOf(bob);

        vm.startPrank(bob);
        tokenA.approve(address(router), type(uint256).max);

        address[] memory path = new address[](2);
        path[0] = address(tokenA);
        path[1] = address(tokenB);

        uint256[] memory amounts = router.swapExactTokensForTokens(
            10 ether,   // amountIn
            0,          // amountOutMin
            path,
            bob,        // to
            block.timestamp + 1000
        );
        vm.stopPrank();

        uint256 bobBalanceAAfter = tokenA.balanceOf(bob);
        uint256 bobBalanceBAfter = tokenB.balanceOf(bob);

        // 验证 tokenA 减少了
        assertEq(bobBalanceABefore - bobBalanceAAfter, 10 ether, "Should spend 10 tokenA");
        // 验证 tokenB 增加了
        assertTrue(bobBalanceBAfter > bobBalanceBBefore, "Should receive tokenB");
        // 验证返回的金额
        assertEq(amounts[0], 10 ether, "Input should match");
        assertEq(amounts[amounts.length - 1], bobBalanceBAfter - bobBalanceBBefore, "Output should match");
    }

    // ============ 测试 5: 移除流动性 ============

    function test_RemoveLiquidity() public {
        // Alice 添加流动性
        factory.createPair(address(tokenA), address(tokenB));
        vm.startPrank(alice);
        tokenA.approve(address(router), type(uint256).max);
        tokenB.approve(address(router), type(uint256).max);
        (,, uint256 liquidity) = router.addLiquidity(
            address(tokenA), address(tokenB),
            100 ether, 200 ether, 0, 0, alice, block.timestamp + 1000
        );

        // Alice 需要授权 LP Token 给 Router
        address pair = factory.getPair(address(tokenA), address(tokenB));
        UniswapV2Pair(pair).approve(address(router), type(uint256).max);

        // Alice 移除一半流动性
        uint256 halfLiquidity = liquidity / 2;
        (uint256 amountA, uint256 amountB) = router.removeLiquidity(
            address(tokenA), address(tokenB),
            halfLiquidity, 0, 0, alice, block.timestamp + 1000
        );
        vm.stopPrank();

        assertTrue(amountA > 0 && amountB > 0, "Should return both tokens");
    }

    // ============ 测试 6: K 值检查 ============

    function test_KInvariant() public {
        // 创建 Pair 并添加流动性
        address pair = factory.createPair(address(tokenA), address(tokenB));
        vm.startPrank(alice);
        tokenA.approve(address(router), type(uint256).max);
        tokenB.approve(address(router), type(uint256).max);
        router.addLiquidity(
            address(tokenA), address(tokenB),
            100 ether, 100 ether, 0, 0, alice, block.timestamp + 1000
        );
        vm.stopPrank();

        // 获取初始 k 值
        (uint112 reserve0Before, uint112 reserve1Before,) = UniswapV2Pair(pair).getReserves();
        uint256 kBefore = uint256(reserve0Before) * uint256(reserve1Before);

        // 执行交换
        vm.startPrank(bob);
        tokenA.approve(address(router), type(uint256).max);
        address[] memory path = new address[](2);
        path[0] = address(tokenA);
        path[1] = address(tokenB);
        router.swapExactTokensForTokens(1 ether, 0, path, bob, block.timestamp + 1000);
        vm.stopPrank();

        // 获取交换后 k 值
        (uint112 reserve0After, uint112 reserve1After,) = UniswapV2Pair(pair).getReserves();
        uint256 kAfter = uint256(reserve0After) * uint256(reserve1After);

        // k 值在交换后应该增加（因为手续费留在了池子中）
        assertTrue(kAfter >= kBefore, "K should not decrease after swap");
    }

    // ============ 测试 7: ETH 交易 ============

    // receive() needed for WETH withdraw to send ETH to test contract
    receive() external payable {}

    function test_ETHWrapper() public {
        // 测试 WETH deposit 和 withdraw
        uint256 balanceBefore = weth.balanceOf(address(this));
        weth.deposit{value: 1 ether}();
        uint256 balanceAfter = weth.balanceOf(address(this));
        assertEq(balanceAfter - balanceBefore, 1 ether, "Should receive WETH");

        weth.withdraw(1 ether);
        assertEq(weth.balanceOf(address(this)), balanceBefore, "Should burn WETH");
    }
}

/**
 * @dev 简单的 Mock ERC20 代币用于测试
 */
contract MockERC20 {
    string public name;
    string public symbol;
    uint8 public decimals;
    uint256 public totalSupply;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    constructor(string memory _name, string memory _symbol, uint8 _decimals) {
        name = _name;
        symbol = _symbol;
        decimals = _decimals;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
        emit Transfer(address(0), to, amount);
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        emit Transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (allowance[from][msg.sender] != type(uint256).max) {
            allowance[from][msg.sender] -= amount;
        }
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
        return true;
    }
}
