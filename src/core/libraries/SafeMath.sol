pragma solidity ^0.8.0;

/**
 * @title SafeMath
 * @dev 安全数学运算库 —— 在 Solidity 0.8+ 中，内置了溢出检查
 * 但为了兼容使用 SafeMath 的合约，此库在 unchecked 块中执行运算
 * 并手动检查溢出，行为与 0.5.x 版本完全一致
 */
library SafeMath {
    function add(uint x, uint y) internal pure returns (uint z) {
        unchecked {
            require((z = x + y) >= x, 'ds-math-add-overflow');
        }
    }

    function sub(uint x, uint y) internal pure returns (uint z) {
        unchecked {
            require((z = x - y) <= x, 'ds-math-sub-underflow');
        }
    }

    function mul(uint x, uint y) internal pure returns (uint z) {
        unchecked {
            require(y == 0 || (z = x * y) / y == x, 'ds-math-mul-overflow');
        }
    }
}
