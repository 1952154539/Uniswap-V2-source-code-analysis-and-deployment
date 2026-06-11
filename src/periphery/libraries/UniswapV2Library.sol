pragma solidity ^0.8.0;

import '../../core/interfaces/IUniswapV2Pair.sol';
import '../../core/libraries/SafeMath.sol';

/**
 * @title UniswapV2Library
 * @dev Uniswap V2 周边库 —— 包含创建交易对和价格计算的核心函数
 *
 * 核心功能：
 * 1. pairFor(): 纯本地计算 Pair 合约地址（无需链上查询）
 * 2. quote(): 基于储备量计算等值代币数量
 * 3. getAmountOut(): 计算给定输入能获得多少输出
 * 4. getAmountIn(): 计算要达到指定输出需要多少输入
 * 5. getAmountsOut/getAmountsIn: 多跳路由的价格计算
 *
 * ============================================================================
 * pairFor() —— CREATE2 地址预计算
 * ============================================================================
 *
 * 这是 Uniswap V2 最关键的 gas 优化之一：
 * - 通过 CREATE2 的确定性，可以纯本地计算 Pair 地址
 * - 避免了 Router 合约中的存储查询，大幅节省 gas
 *
 * CREATE2 地址公式：
 * address = keccak256(0xff + creator + salt + init_code_hash) 的后 20 字节
 *
 * 其中：
 * - 0xff: CREATE2 的前缀常量
 * - creator: Factory 合约地址
 * - salt: keccak256(abi.encodePacked(token0, token1))
 * - init_code_hash: 合约 creation bytecode 的 keccak256 哈希
 *
 * init_code_hash 的作用：
 * - 这是 UniswapV2Pair 合约的 creation bytecode（包含构造函数）的 keccak256 哈希
 * - 是一个固定值，只要 Pair 合约不变，hash 就不变
 * - 注意：不同链上同一源码编译出来的 bytecode 可能不同（如 Solidity 版本差异）
 * - 官方 init_code_hash: 96e8ac4277198ff8b6f785478aa9a39f403cb768dd02cbee326c3e7da348845f
 *
 * ============================================================================
 * 价格计算公式
 * ============================================================================
 *
 * getAmountOut (给定输入，计算输出):
 *   amountOut = (amountIn * 997 * reserveOut) / (reserveIn * 1000 + amountIn * 997)
 *
 *   推导：dy = 0.997 * dx * y / (x + 0.997 * dx)
 *   这是恒定乘积 x*y = k 扣除 0.3% 手续费后的精确公式
 *
 * getAmountIn (给定输出，计算所需输入):
 *   amountIn = (reserveIn * amountOut * 1000) / ((reserveOut - amountOut) * 997) + 1
 *
 *   推导：dx = x * dy / (0.997 * (y - dy))
 *   +1 是为了向上取整（ceil），确保用户输入量足够
 */
library UniswapV2Library {
    using SafeMath for uint;

    /**
     * @dev 对两个 token 地址按大小排序
     * 排序规则：token0 < token1
     * 这是 Uniswap V2 的基础约定，避免同一对代币出现两个交易对
     */
    function sortTokens(address tokenA, address tokenB) internal pure returns (address token0, address token1) {
        require(tokenA != tokenB, 'UniswapV2Library: IDENTICAL_ADDRESSES');
        (token0, token1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
        require(token0 != address(0), 'UniswapV2Library: ZERO_ADDRESS');
    }

    /**
     * @dev 纯本地计算 Pair 合约的 CREATE2 地址
     *
     * 为什么不需要链上查询？
     * - CREATE2 的地址完全由 Factory 地址 + salt + init_code 决定
     * - 只要确定了 token0, token1 和 Factory 地址，Pair 地址就唯一确定了
     * - 这比调用 Factory.getPair() 便宜得多（省去了 CALL 和 SLOAD 的 gas 费）
     *
     * @param factory Factory 合约地址
     * @param tokenA 代币 A 地址
     * @param tokenB 代币 B 地址
     * @return pair 预期的 Pair 合约地址
     *
     * 重要：init_code_hash 必须与部署的 Pair 合约 creation bytecode 的哈希匹配
     * 如果 Pair 合约源码或编译器版本不同，init_code_hash 会不同，导致地址不匹配
     */
    function pairFor(address factory, address tokenA, address tokenB) internal pure returns (address pair) {
        (address token0, address token1) = sortTokens(tokenA, tokenB);
        pair = address(uint160(uint256(keccak256(abi.encodePacked(
                hex'ff',                                                              // CREATE2 前缀
                factory,                                                              // 部署者（Factory）
                keccak256(abi.encodePacked(token0, token1)),                          // salt
                hex'dfa9ecf0780cc8bb93507f8ce5f8b7c6e6ca9f4df3b2a35e082652c214c27eac'  // init_code_hash (generated from this project's compiled Pair bytecode)
            )))));
    }

    /**
     * @dev 获取储备量并按 tokenA/tokenB 顺序返回
     *
     * 注意：Pair 内部按 token0/token1 排序，但外部调用者可能按任意顺序
     * 此函数负责排序映射，确保返回的顺序与输入的 tokenA/tokenB 一致
     */
    function getReserves(address factory, address tokenA, address tokenB) internal view returns (uint reserveA, uint reserveB) {
        (address token0,) = sortTokens(tokenA, tokenB);
        (uint reserve0, uint reserve1,) = IUniswapV2Pair(pairFor(factory, tokenA, tokenB)).getReserves();
        (reserveA, reserveB) = tokenA == token0 ? (reserve0, reserve1) : (reserve1, reserve0);
    }

    /**
     * @dev 给定一个资产的数量和储备量，计算另一个资产的等值数量
     *
     * 这是简单的比例计算，不扣除手续费：
     * amountB = amountA * reserveB / reserveA
     *
     * 使用场景：计算添加流动性时最优的代币配比
     */
    function quote(uint amountA, uint reserveA, uint reserveB) internal pure returns (uint amountB) {
        require(amountA > 0, 'UniswapV2Library: INSUFFICIENT_AMOUNT');
        require(reserveA > 0 && reserveB > 0, 'UniswapV2Library: INSUFFICIENT_LIQUIDITY');
        amountB = amountA.mul(reserveB) / reserveA;
    }

    /**
     * @dev 给定输入金额和储备量，计算最大输出金额（考虑 0.3% 手续费）
     *
     * 公式：
     * amountOut = (amountIn * 997 * reserveOut) / (reserveIn * 1000 + amountIn * 997)
     *
     * 推导过程：
     * 恒定乘积：x * y = k
     * 扣除手续费后：(x + 0.997*dx) * (y - dy) = x * y
     * 展开：x*y - x*dy + 0.997*dx*y - 0.997*dx*dy = x*y
     * 消去 x*y：-x*dy + 0.997*dx*y - 0.997*dx*dy = 0
     * 解得：dy = 0.997 * dx * y / (x + 0.997 * dx)
     * 即：amountOut = amountIn * 997 * reserveOut / (reserveIn * 1000 + amountIn * 997)
     *
     * @param amountIn 输入金额
     * @param reserveIn 输入代币储备量
     * @param reserveOut 输出代币储备量
     * @return amountOut 输出金额
     */
    function getAmountOut(uint amountIn, uint reserveIn, uint reserveOut) internal pure returns (uint amountOut) {
        require(amountIn > 0, 'UniswapV2Library: INSUFFICIENT_INPUT_AMOUNT');
        require(reserveIn > 0 && reserveOut > 0, 'UniswapV2Library: INSUFFICIENT_LIQUIDITY');

        uint amountInWithFee = amountIn.mul(997);           // 扣除手续费后的有效输入
        uint numerator = amountInWithFee.mul(reserveOut);    // 分子
        uint denominator = reserveIn.mul(1000).add(amountInWithFee); // 分母
        amountOut = numerator / denominator;
    }

    /**
     * @dev 给定期望的输出金额和储备量，计算所需的输入金额（考虑 0.3% 手续费）
     *
     * 公式：
     * amountIn = (reserveIn * amountOut * 1000) / ((reserveOut - amountOut) * 997) + 1
     *
     * 推导过程（从 getAmountOut 反推）：
     * 从 dy = 0.997 * dx * y / (x + 0.997 * dx)
     * 解出 dx：dx = x * dy / (0.997 * (y - dy))
     * 即：amountIn = reserveIn * amountOut * 1000 / ((reserveOut - amountOut) * 997) + 1
     *
     * +1 的原因：
     * - Solidity 除法向下取整
     * - 我们要确保输入足够（向上取整），否则可能因差 1 wei 导致交易失败
     *
     * @param amountOut 期望的输出金额
     * @param reserveIn 输入代币储备量
     * @param reserveOut 输出代币储备量
     * @return amountIn 所需输入金额
     */
    function getAmountIn(uint amountOut, uint reserveIn, uint reserveOut) internal pure returns (uint amountIn) {
        require(amountOut > 0, 'UniswapV2Library: INSUFFICIENT_OUTPUT_AMOUNT');
        require(reserveIn > 0 && reserveOut > 0, 'UniswapV2Library: INSUFFICIENT_LIQUIDITY');

        uint numerator = reserveIn.mul(amountOut).mul(1000);
        uint denominator = reserveOut.sub(amountOut).mul(997);
        amountIn = (numerator / denominator).add(1); // +1 向上取整，确保用户输入足够
    }

    /**
     * @dev 链式调用 getAmountOut，计算多跳交易的每步输出
     *
     * 多跳路由示例（tokenA → tokenB → tokenC）：
     * 1. Pair(tokenA, tokenB): 用 tokenA 换 tokenB
     * 2. Pair(tokenB, tokenC): 用 tokenB 换 tokenC
     *
     * @param factory Factory 合约地址
     * @param amountIn 初始输入金额
     * @param path 交易路径（代币地址数组）
     * @return amounts 每步的金额（第 0 个是输入，后续是每步输出）
     */
    function getAmountsOut(address factory, uint amountIn, address[] memory path) internal view returns (uint[] memory amounts) {
        require(path.length >= 2, 'UniswapV2Library: INVALID_PATH');
        amounts = new uint[](path.length);
        amounts[0] = amountIn;

        for (uint i; i < path.length - 1; i++) {
            (uint reserveIn, uint reserveOut) = getReserves(factory, path[i], path[i + 1]);
            amounts[i + 1] = getAmountOut(amounts[i], reserveIn, reserveOut);
        }
    }

    /**
     * @dev 链式调用 getAmountIn，从期望输出反推每步所需输入
     *
     * @param factory Factory 合约地址
     * @param amountOut 期望的最终输出金额
     * @param path 交易路径（代币地址数组）
     * @return amounts 每步的金额（最后一个是最終输出，往前是每步所需输入）
     */
    function getAmountsIn(address factory, uint amountOut, address[] memory path) internal view returns (uint[] memory amounts) {
        require(path.length >= 2, 'UniswapV2Library: INVALID_PATH');
        amounts = new uint[](path.length);
        amounts[amounts.length - 1] = amountOut;

        for (uint i = path.length - 1; i > 0; i--) {
            (uint reserveIn, uint reserveOut) = getReserves(factory, path[i - 1], path[i]);
            amounts[i - 1] = getAmountIn(amounts[i], reserveIn, reserveOut);
        }
    }
}
