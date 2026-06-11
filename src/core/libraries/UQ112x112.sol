pragma solidity ^0.8.0;

/**
 * @title UQ112x112
 * @dev 无符号 112x112 位定点数库
 *
 * Q 格式定点数（Q-number format）：
 * - UQ112x112 表示一个小数，其中 112 位用于整数部分，112 位用于小数部分
 * - 总共使用 uint224（224 位）存储
 *
 * 表示范围：
 * - 整数部分：[0, 2^112 - 1]
 * - 小数精度：1 / 2^112 ≈ 1.93 * 10^-34
 * - 精度极高，远超实际需要
 *
 * 在 Uniswap V2 中的应用 —— 价格预言机：
 * - 用 UQ112x112 表示 token0/token1 的价格
 * - 价格 = reserve1 / reserve0
 * - 先编码：price = UQ112x112.encode(reserve1) / reserve0
 * - 即：price = (reserve1 * 2^112) / reserve0
 * - 结果仍为 UQ112x112，但使用时需注意精度
 *
 * 为什么需要定点数？
 * - Solidity 不支持浮点数
 * - EVM 中除法会向下取整，丢失精度
 * - 先乘以 2^112 放大，再除法，可以保留 112 位小数精度
 * - 对于 TWAP 的价格累积，精度至关重要
 *
 * 安全性：
 * - encode 函数：uint112 * 2^112 最多 = 2^224 - 2^112，不会溢出 uint224
 * - uqdiv 函数：uint224 / uint112 最多 = 2^224 / 1 = 2^224，结果在 uint224 范围内
 */
library UQ112x112 {
    // Q = 2^112，缩放因子
    uint224 constant Q112 = 2**112;

    /**
     * @dev 将 uint112 编码为 UQ112x112 格式
     * @param y 要编码的 uint112 值
     * @return z UQ112x112 格式的值（= y * 2^112）
     *
     * 示例：
     * - encode(1) = 2^112 ≈ 5.19 * 10^33
     * - encode(100) = 100 * 2^112
     */
    function encode(uint112 y) internal pure returns (uint224 z) {
        z = uint224(y) * Q112; // 永不溢出：uint112 * 2^112 <= uint224
    }

    /**
     * @dev UQ112x112 除以 uint112，返回 UQ112x112
     * @param x UQ112x112 格式的被除数
     * @param y uint112 除数
     * @return z UQ112x112 格式的商
     *
     * 示例：
     * - uqdiv(encode(100), 3) = (100 * 2^112) / 3 ≈ 33.333... * 2^112
     * - 保留了 112 位小数精度
     */
    function uqdiv(uint224 x, uint112 y) internal pure returns (uint224 z) {
        z = x / uint224(y);
    }
}
