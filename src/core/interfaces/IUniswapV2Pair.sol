pragma solidity >=0.5.0;

/**
 * @title IUniswapV2Pair
 * @dev Uniswap V2 Pair 接口
 *
 * 注意：ERC20 基础函数（approve, transfer, transferFrom, permit 等）
 * 通过继承的 UniswapV2ERC20 合约提供，不在此接口中重复声明
 * 这避免了 Solidity 0.8+ 的多重继承冲突
 */
interface IUniswapV2Pair {
    // Pair 特有事件
    event Mint(address indexed sender, uint amount0, uint amount1);
    event Burn(address indexed sender, uint amount0, uint amount1, address indexed to);
    event Swap(
        address indexed sender,
        uint amount0In,
        uint amount1In,
        uint amount0Out,
        uint amount1Out,
        address indexed to
    );
    event Sync(uint112 reserve0, uint112 reserve1);

    // Pair 核心函数
    function MINIMUM_LIQUIDITY() external pure returns (uint);
    function factory() external view returns (address);
    function token0() external view returns (address);
    function token1() external view returns (address);
    function getReserves() external view returns (uint112 reserve0, uint112 reserve1, uint32 blockTimestampLast);
    function price0CumulativeLast() external view returns (uint);
    function price1CumulativeLast() external view returns (uint);
    function kLast() external view returns (uint);

    function mint(address to) external returns (uint liquidity);
    function burn(address to) external returns (uint amount0, uint amount1);
    function swap(uint amount0Out, uint amount1Out, address to, bytes calldata data) external;
    function skim(address to) external;
    function sync() external;

    function initialize(address, address) external;
}
