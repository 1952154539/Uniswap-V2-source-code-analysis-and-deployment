pragma solidity ^0.8.0;

import './interfaces/IUniswapV2Factory.sol';
import './UniswapV2Pair.sol';

/**
 * @title UniswapV2Factory
 * @dev Uniswap V2 工厂合约
 *
 * 核心功能：
 * 1. 创建新的交易对（Pair）合约
 * 2. 管理协议费用收款地址（feeTo）
 * 3. 维护所有已创建交易对的注册表
 *
 * 架构说明：
 * - Factory 是 Uniswap V2 的入口点，所有交易对都由它创建
 * - 使用 CREATE2 操作码创建交易对，实现确定性的合约地址
 * - 每个交易对只创建一次，由 token0 和 token1 地址唯一确定
 *
 * CREATE2 原理：
 * - CREATE2 允许在合约部署前预计算其地址
 * - 地址 = keccak256(0xff + 部署者地址 + salt + init_code_hash)
 * - 由于地址确定，Router 可以在不查询链上的情况下计算出 Pair 地址
 * - 这对路由合约的 gas 优化至关重要
 *
 * Token 排序规则：
 * - token0 < token1（按地址大小排序）
 * - 这个规则确保两个 token 只对应一个交易对（避免 tokenA-tokenB 和 tokenB-tokenA 重复）
 * - 排序后的地址用于确定 CREATE2 的 salt
 */
contract UniswapV2Factory is IUniswapV2Factory {
    // ============ 状态变量 ============

    address public feeTo;          // 协议费用收款地址（零地址表示协议费用关闭）
    address public feeToSetter;    // 有权设置 feeTo 的管理员地址

    // 双向映射：通过两个 token 地址查询其交易对地址
    // getPair[token0][token1] 和 getPair[token1][token0] 返回相同值
    mapping(address => mapping(address => address)) public getPair;

    // 所有已创建交易对的数组，方便外部遍历
    address[] public allPairs;

    // ============ 构造函数 ============

    /**
     * @param _feeToSetter 协议费用管理员的初始地址
     *
     * 注意：feeTo 初始为 address(0)，表示协议费用默认关闭
     * 只有 feeToSetter 可以修改 feeTo 和 feeToSetter
     */
    constructor(address _feeToSetter) {
        feeToSetter = _feeToSetter;
    }

    // ============ 查询接口 ============

    function allPairsLength() external view returns (uint) {
        return allPairs.length;
    }

    // ============ 核心功能 ============

    /**
     * @dev 创建新的交易对
     *
     * 工作流程：
     * 1. 验证 tokenA != tokenB（不能自己和自己交易）
     * 2. 按地址大小排序，确定 token0 和 token1
     * 3. 检查 token0 不为零地址
     * 4. 检查该交易对尚不存在（单一检查足够，因为双向映射）
     * 5. 使用 CREATE2 部署 Pair 合约
     * 6. 调用 Pair.initialize() 设置两个 token 地址
     * 7. 更新映射和数组
     *
     * @param tokenA 第一个 token 地址
     * @param tokenB 第二个 token 地址
     * @return pair 新创建的交易对合约地址
     *
     * CREATE2 细节：
     * - salt = keccak256(abi.encodePacked(token0, token1))
     * - 使用 token0 和 token1 的打包哈希作为 salt
     * - 这确保了同一对 token 在任何链上产生相同的 Pair 地址（只要 Factory 地址相同）
     *
     * 为什么要用 CREATE2 而不是 CREATE？
     * - CREATE 的地址取决于 nonce，不可预测
     * - CREATE2 的地址只取决于 部署者 + salt + init_code，完全确定
     * - Router 合约通过 UniswapV2Library.pairFor() 可以纯本地计算 Pair 地址
     * - 避免了链上查询，大幅节省 gas
     */
    function createPair(address tokenA, address tokenB) external returns (address pair) {
        require(tokenA != tokenB, 'UniswapV2: IDENTICAL_ADDRESSES');
        (address token0, address token1) = tokenA < tokenB ? (tokenA, tokenB) : (tokenB, tokenA);
        require(token0 != address(0), 'UniswapV2: ZERO_ADDRESS');
        require(getPair[token0][token1] == address(0), 'UniswapV2: PAIR_EXISTS');

        // 获取 Pair 合约的 creation bytecode（包含构造函数代码）
        bytes memory bytecode = type(UniswapV2Pair).creationCode;

        // 计算 CREATE2 的 salt
        bytes32 salt = keccak256(abi.encodePacked(token0, token1));

        // 使用 inline assembly 执行 CREATE2
        assembly {
            pair := create2(0, add(bytecode, 32), mload(bytecode), salt)
        }

        // 初始化 Pair 合约，设置两个 token 地址
        // 只有 Factory 可以调用 initialize()（Pair 中检查了 msg.sender == factory）
        IUniswapV2Pair(pair).initialize(token0, token1);

        // 双向记录交易对地址，方便正反查询
        getPair[token0][token1] = pair;
        getPair[token1][token0] = pair;

        // 添加到全局列表
        allPairs.push(pair);

        emit PairCreated(token0, token1, pair, allPairs.length);
    }

    // ============ 权限管理 ============

    /**
     * @dev 设置协议费用收款地址
     *
     * 协议费用机制：
     * - 如果 feeTo 不为零地址，每次 mint/burn 流动性时，会铸造额外的 LP Token 给 feeTo
     * - 协议费用相当于 1/6 的流动性增长（sqrt(k) 的增长）
     * - 只有 feeToSetter 可以修改
     *
     * 费用计算公式（在 Pair._mintFee 中实现）：
     * liquidity = totalSupply * (sqrt(k) - sqrt(kLast)) / (5 * sqrt(k) + sqrt(kLast))
     * 这相当于收取了交易手续费积攒的 1/6 作为协议费用
     */
    function setFeeTo(address _feeTo) external {
        require(msg.sender == feeToSetter, 'UniswapV2: FORBIDDEN');
        feeTo = _feeTo;
    }

    /**
     * @dev 设置协议费用管理员地址
     * 可以将管理权转移给另一个地址（如治理合约）
     */
    function setFeeToSetter(address _feeToSetter) external {
        require(msg.sender == feeToSetter, 'UniswapV2: FORBIDDEN');
        feeToSetter = _feeToSetter;
    }
}
