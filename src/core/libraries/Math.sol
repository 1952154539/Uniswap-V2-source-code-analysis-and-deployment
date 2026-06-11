pragma solidity ^0.8.0;

/**
 * @title Math
 * @dev 数学工具库 - 提供最小值比较和平方根计算
 *
 * 平方根使用巴比伦方法（Babylonian Method）：
 * - 这是求平方根的迭代算法，又称为 Hero 的方法
 * - 原理：对于任意正数 S，其平方根一定在 x 和 S/x 之间
 * - 迭代公式：x_next = (x + S/x) / 2
 * - 每次迭代，x 越来越接近 sqrt(S)
 * - 当 x >= x_next 时停止（即不再变小时收敛）
 *
 * 收敛性证明：
 * - 设真实平方根为 r，则 x * (S/x) = S = r^2
 * - 算术平均 >= 几何平均：(x + S/x) / 2 >= sqrt(x * S/x) = r
 * - 即 x_next >= r，序列从上方单调递减收敛到 r
 *
 * Gas 消耗：
 * - sqrt(2^256) ≈ 2^128，初始猜测 x = y/2 + 1
 * - 收敛很快：通常 7-8 次迭代就足够
 */
library Math {
    /**
     * @dev 返回两个数中较小的一个
     */
    function min(uint x, uint y) internal pure returns (uint z) {
        z = x < y ? x : y;
    }

    /**
     * @dev 巴比伦方法计算平方根（整数近似，向下取整）
     *
     * @param y 要计算平方根的数
     * @return z floor(sqrt(y))
     *
     * 特殊情况：
     * - y == 0: 返回 0
     * - y == 1,2,3: 返回 1（sqrt(1)=1, sqrt(2)≈1.414, sqrt(3)≈1.732）
     * - y >= 4: 使用迭代法
     *
     * 迭代过程示例（y=25）：
     * x=13.5, z=25 → x=13.5, z=13 → x=7.46, z=7 → x=5.23, z=5 → 停止
     */
    function sqrt(uint y) internal pure returns (uint z) {
        if (y > 3) {
            z = y;
            uint x = y / 2 + 1; // 初始猜测值，略大于 sqrt(y)/2
            while (x < z) {
                z = x;
                x = (y / x + x) / 2; // 巴比伦迭代公式
            }
        } else if (y != 0) {
            z = 1;
        }
    }
}
