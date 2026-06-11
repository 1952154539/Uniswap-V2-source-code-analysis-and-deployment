pragma solidity ^0.8.0;

import './interfaces/IUniswapV2Pair.sol';
import './UniswapV2ERC20.sol';
import './libraries/Math.sol';
import './libraries/UQ112x112.sol';
import './interfaces/IERC20.sol';
import './interfaces/IUniswapV2Factory.sol';
import './interfaces/IUniswapV2Callee.sol';

/**
 * @title UniswapV2Pair
 * @dev Uniswap V2 交易对合约 —— 这是整个 Uniswap V2 协议的核心
 *
 * ============================================================================
 * 一、AMM（自动做市商）核心机制
 * ============================================================================
 *
 * Uniswap V2 使用恒定乘积做市商模型：x * y = k
 * - x = token0 的储备量 (reserve0)
 * - y = token1 的储备量 (reserve1)
 * - k = 恒定乘积（在实际交易中，k 只会增加不会减少）
 *
 * 定价原理：
 * - 交易前池子有 (x, y)，用户输入 dx 个 token0
 * - 根据 x * y = k，用户应获得 dy = y - k/(x+dx) = y * dx / (x + dx)
 * - 实际 Uniswap V2 会收取 0.3% 手续费，所以实际输入为 0.997*dx
 * - 最终公式：dy = 0.997 * dx * y / (x + 0.997 * dx)
 *
 * ============================================================================
 * 二、流动性提供 (LP) 机制
 * ============================================================================
 *
 * 添加流动性：
 * - 首次添加：liquidity = sqrt(x*y) - MINIMUM_LIQUIDITY
 * - 非首次：liquidity = min(amount0 * totalSupply / reserve0, amount1 * totalSupply / reserve1)
 * - LP Token 代表用户在池子中的份额
 *
 * 移除流动性：
 * - amount0 = liquidity * balance0 / totalSupply
 * - amount1 = liquidity * balance1 / totalSupply
 *
 * ============================================================================
 * 三、协议费用机制
 * ============================================================================
 *
 * 协议费用从交易手续费中抽取 1/6：
 * - 交易手续费 = 0.3%（30 bps）
 * - 协议费用 = 0.05%（5 bps）= 0.3% 的 1/6
 * - LP 实际获得 = 0.25%（25 bps）
 *
 * 实现方式：
 * - 每次 mint/burn 时调用 _mintFee()
 * - 通过 sqrt(k) 的增长计算协议费用
 * - 费用铸造为 LP Token 发送给 feeTo 地址
 *
 * ============================================================================
 * 四、价格预言机（TWAP）
 * ============================================================================
 *
 * Uniswap V2 内置了时间加权平均价格（TWAP）预言机：
 * - price0CumulativeLast = Σ(price_of_token0 * time_elapsed)
 * - price1CumulativeLast = Σ(price_of_token1 * time_elapsed)
 * - 时间加权价格 = (priceCumulativeLast_last - priceCumulativeLast_first) / (timestamp_last - timestamp_first)
 * - 使用 UQ112x112 定点数存储价格，保证精度
 *
 * 抗操纵性：
 * - 由于是时间加权，单笔交易无法大幅改变 TWAP
 * - 需要连续多个区块的操纵才能显著影响价格
 * - 操纵成本极高，使得闪电贷攻击难以奏效
 *
 * ============================================================================
 * 五、闪电贷（Flash Swap）
 * ============================================================================
 *
 * swap() 函数支持闪电贷：
 * - 用户可以零成本借出代币，只要在回调中归还即可
 * - 使用方式：amount0Out > 0 借出 token0，在 uniswapV2Call 中归还 token1（或反之）
 * - 不收取手续费的特殊情况：借出 token 后归还同种 token（套利场景）
 * - 如果 data.length > 0，会调用接收者的 uniswapV2Call
 *
 * ============================================================================
 * 六、重入锁（Reentrancy Lock）
 * ============================================================================
 *
 * 使用简单的互斥锁防止重入攻击：
 * - unlocked = 1 表示未锁定
 * - lock 修饰器将 unlocked 设为 0 后执行，执行完恢复为 1
 * - 保护 mint/burn/swap 函数，防止闪电贷攻击中的重入
 */
contract UniswapV2Pair is IUniswapV2Pair, UniswapV2ERC20 {
    using SafeMath  for uint;
    using UQ112x112 for uint224;

    // ============ 常量 ============

    // 最小流动性：首次添加流动性时，会永久锁定 1000 wei 的 LP Token
    // 目的：防止第一个 LP 通过极小金额操纵池子，也防止除以零
    uint public constant MINIMUM_LIQUIDITY = 10**3;

    // transfer() 函数选择器，用于底层的 token 转账 call
    bytes4 private constant SELECTOR = bytes4(keccak256(bytes('transfer(address,uint256)')));

    // ============ 不可变状态变量 ============

    address public factory;   // Factory 合约地址（在构造函数中设置，不可更改）
    address public token0;    // 排序后的第一个 token 地址（较小者）
    address public token1;    // 排序后的第二个 token 地址（较大者）

    // ============ 储备量和预言机状态 ============

    // reserve0, reserve1, blockTimestampLast 打包在同一个存储槽中
    // Solidity 编译器会将连续的 uint112(14字节) + uint112(14字节) + uint32(4字节) = 32字节
    // 这是 gas 优化：三个变量共享单个 32 字节的存储槽，读写只需一次 SSTORE/SLOAD
    uint112 private reserve0;           // token0 储备量
    uint112 private reserve1;           // token1 储备量
    uint32  private blockTimestampLast; // 上次更新时的区块时间戳

    // 价格累积器（时间加权）
    // 每次 _update() 调用时累加：price * timeElapsed
    // 由于会溢出，使用 uint（最大 2^256-1），溢出不报错（这是有意为之）
    uint public price0CumulativeLast;
    uint public price1CumulativeLast;

    // 最近一次流动性事件（mint/burn）后的 k = reserve0 * reserve1
    // 用于计算协议费用：如果 feeOn 开启，通过 sqrt(k) 的增长来计算
    uint public kLast;

    // ============ 重入锁 ============

    uint private unlocked = 1;
    modifier lock() {
        require(unlocked == 1, 'UniswapV2: LOCKED');
        unlocked = 0;
        _;
        unlocked = 1;
    }

    // ============ 只读函数 ============

    /**
     * @dev 获取当前储备量和最后更新时间
     * 返回打包在同一存储槽的三个值
     */
    function getReserves() public view returns (uint112 _reserve0, uint112 _reserve1, uint32 _blockTimestampLast) {
        _reserve0 = reserve0;
        _reserve1 = reserve1;
        _blockTimestampLast = blockTimestampLast;
    }

    // ============ 内部辅助函数 ============

    /**
     * @dev 安全转账函数
     *
     * 为什么不用 IERC20(token).transfer(to, value) 直接调用？
     * - 部分 ERC20 代币的 transfer 不返回 bool 值（如 USDT）
     * - 如果使用 interface 调用，会期望返回值，但实际没有，导致 revert
     * - 使用底层 call 可以兼容各种 ERC20 实现
     * - 成功条件：call 成功 且 (返回数据为空 或 返回 true)
     */
    function _safeTransfer(address token, address to, uint value) private {
        (bool success, bytes memory data) = token.call(abi.encodeWithSelector(SELECTOR, to, value));
        require(success && (data.length == 0 || abi.decode(data, (bool))), 'UniswapV2: TRANSFER_FAILED');
    }

    // ============ 事件 ============

    // ============ 构造函数和初始化 ============

    /**
     * @dev 构造函数
     * 由于使用 CREATE2 部署，构造函数只设置 factory 地址
     * token0 和 token1 在 initialize() 中设置
     */
    constructor() {
        factory = msg.sender;
    }

    /**
     * @dev 初始化函数
     *
     * 由 Factory 在创建 Pair 后立即调用
     * 只有 Factory 可以调用（检查 msg.sender == factory）
     *
     * 注意：由于使用 CREATE2，构造函数和 initialize 是分开的
     * 因为 CREATE2 的地址只取决于 creationCode，不能包含构造参数
     * 而 token0/token1 作为构造参数会影响地址确定性
     */
    function initialize(address _token0, address _token1) external {
        require(msg.sender == factory, 'UniswapV2: FORBIDDEN');
        token0 = _token0;
        token1 = _token1;
    }

    // ============ 核心状态更新函数 ============

    /**
     * @dev 更新储备量和价格累积器
     *
     * 这个函数在每次 mint/burn/swap 后都会被调用，是状态同步的核心
     *
     * @param balance0 Pair 合约持有的 token0 实际余额
     * @param balance1 Pair 合约持有的 token1 实际余额
     * @param _reserve0 当前的储备量记录（更新前）
     * @param _reserve1 当前的储备量记录（更新前）
     *
     * 设计要点：
     * 1. 储备量在每次操作后更新为当前余额（balance）而非增量
     *    这允许 "乐观转账" 模式：先转出代币，再检查余额
     * 2. 价格累积器按时间加权：price * timeElapsed
     *    每个区块只累加一次（timeElapsed == 0 时跳过）
     * 3. 只有当两个储备量都不为 0 时才更新价格
     *    （避免空池时的无效价格）
     *
     * 溢出处理：
     * - blockTimestamp 使用 uint32，每 ~136 年溢出一次
     * - priceCumulativeLast 使用 uint，溢出是设计意图
     * - 溢出不会影响 TWAP 计算的正确性（差值不变）
     */
    function _update(uint balance0, uint balance1, uint112 _reserve0, uint112 _reserve1) private {
        // 安全检查：余额不能超过 uint112 最大值
        // 这实际限制了池子的最大流动性为 ~5.19 * 10^33 个最小单位
        require(balance0 <= type(uint112).max && balance1 <= type(uint112).max, 'UniswapV2: OVERFLOW');
        // Note: type(uint112).max replaces uint112(-1) for 0.8+ compatibility

        // 注意：以下溢出是有意为之
        // Solidity 0.8+ 默认检查溢出，需要用 unchecked 包裹
        uint32 blockTimestamp = uint32(block.timestamp % 2**32);
        uint32 timeElapsed;
        unchecked {
            // 溢出是设计意图：当 blockTimestamp < blockTimestampLast 时
            // 利用 uint32 的模运算特性，差值仍为正确的时间间隔
            timeElapsed = blockTimestamp - blockTimestampLast;
        }

        // 只有时间流逝且两个储备量都不为 0 时才更新价格累积器
        if (timeElapsed > 0 && _reserve0 != 0 && _reserve1 != 0) {
            /**
             * 价格累加原理：
             * price0 = reserve1 / reserve0（token0 的价格，以 token1 计价）
             * 但由于 Solidity 不支持浮点数，使用 UQ112x112 定点数表示
             * UQ112x112.encode(reserve1) = reserve1 * 2^112
             * price0 = (reserve1 * 2^112) / reserve0
             * price0CumulativeLast += price0 * timeElapsed
             *
             * 乘法不会溢出：UQ112x112.encode(_reserve1) 最大 ~2^224
             * 除法后结果最大 ~2^112，乘以 timeElapsed（uint32）最大 ~2^144
             * 存储到 uint256 绰绰有余
             *
             * 注意：价格累积器的溢出也是有意为之
             * 因为 TWAP = (cumulativeLast - cumulativeFirst) / timeElapsed
             * 只要差值计算使用相同的溢出起点，溢出不影响结果
             */
            unchecked {
                price0CumulativeLast += uint(UQ112x112.encode(_reserve1).uqdiv(_reserve0)) * timeElapsed;
                price1CumulativeLast += uint(UQ112x112.encode(_reserve0).uqdiv(_reserve1)) * timeElapsed;
            }
        }

        // 更新储备量
        reserve0 = uint112(balance0);
        reserve1 = uint112(balance1);
        blockTimestampLast = blockTimestamp;

        // 发送 Sync 事件，供链下应用同步状态
        emit Sync(reserve0, reserve1);
    }

    // ============ 协议费用计算 ============

    /**
     * @dev 计算并铸造协议费用
     *
     * 工作原理：
     * 1. 每次 mint/burn 时调用，检查 feeOn 状态
     * 2. 如果协议费用开启，比较当前 sqrt(k) 和上次记录时的 sqrt(kLast)
     * 3. 协议费用 = 1/6 * (sqrt(k) 的增长部分对应的 LP Token)
     *
     * 数学推导：
     * 假设上次 mint/burn 时的 sqrt(k) = kLast_sqrt
     * 本次的 sqrt(k) = k_sqrt
     * 增长 = k_sqrt - kLast_sqrt
     *
     * 费用公式：liquidity = totalSupply * (k_sqrt - kLast_sqrt) / (5 * k_sqrt + kLast_sqrt)
     *
     * 为什么是 1/6？
     * - 分母 = 5 * k_sqrt + kLast_sqrt ≈ 6 * 平均值
     * - 分子 = k_sqrt - kLast_sqrt
     * - 比例 ≈ 1/6（当 k_sqrt 和 kLast_sqrt 接近时精确为 1/6）
     *
     * 设计意图：
     * - 通过铸造额外的 LP Token 给 feeTo 来抽取 1/6 的手续费增长
     * - feeTo 持有的 LP Token 会在未来 burn 时获取相应的代币
     *
     * @return feeOn 协议费用是否开启
     */
    function _mintFee(uint112 _reserve0, uint112 _reserve1) private returns (bool feeOn) {
        address feeTo = IUniswapV2Factory(factory).feeTo();
        feeOn = feeTo != address(0);
        uint _kLast = kLast;

        if (feeOn) {
            if (_kLast != 0) {
                uint rootK = Math.sqrt(uint(_reserve0).mul(_reserve1));
                uint rootKLast = Math.sqrt(_kLast);

                // 只有 k 增长了才收取费用
                if (rootK > rootKLast) {
                    // 协议费用计算公式：liquidity = totalSupply * (ΔsqrtK) / (5*sqrtK + sqrtKLast)
                    uint numerator = totalSupply.mul(rootK.sub(rootKLast));
                    uint denominator = rootK.mul(5).add(rootKLast);
                    uint liquidity = numerator / denominator;

                    // 只有流动性 > 0 时才铸造（节省 gas）
                    if (liquidity > 0) _mint(feeTo, liquidity);
                }
            }
        } else if (_kLast != 0) {
            // 如果协议费用被关闭，重置 kLast 为 0
            // 这确保了当费用重新开启时，不会收取历史积累的费用
            kLast = 0;
        }
    }

    // ============ 添加流动性 (Mint) ============

    /**
     * @dev 添加流动性，铸造 LP Token
     *
     * 工作流程：
     * 1. 获取当前储备量和实际余额
     * 2. 计算用户转入的金额：amount = balance - reserve
     * 3. 计算协议费用
     * 4. 根据是否为首次添加，用不同公式计算 LP Token 数量
     * 5. 铸造 LP Token 给用户
     * 6. 更新储备量
     *
     * 首次添加流动性：
     * - liquidity = sqrt(amount0 * amount1) - MINIMUM_LIQUIDITY
     * - MINIMUM_LIQUIDITY（1000 wei）被永久锁定在零地址
     * - 目的：防止第一个 LP 提供极小额流动性并轻易操纵价格
     *
     * 非首次添加：
     * - liquidity = min(amount0 * totalSupply / reserve0, amount1 * totalSupply / reserve1)
     * - 取两种 token 中比例较小的，确保用户按当前池比例添加
     * - 多余的 token 由 Router 在添加流动性前处理
     *
     * @param to 接收 LP Token 的地址
     * @return liquidity 铸造的 LP Token 数量
     */
    function mint(address to) external lock returns (uint liquidity) {
        (uint112 _reserve0, uint112 _reserve1,) = getReserves();

        // 获取当前实际余额
        uint balance0 = IERC20(token0).balanceOf(address(this));
        uint balance1 = IERC20(token1).balanceOf(address(this));

        // 计算用户转入的量 = 当前余额 - 上次记录的储备量
        uint amount0 = balance0.sub(_reserve0);
        uint amount1 = balance1.sub(_reserve1);

        // 先计算协议费用（可能铸造新的 LP Token，改变 totalSupply）
        bool feeOn = _mintFee(_reserve0, _reserve1);

        // 必须在 _mintFee 之后读取 totalSupply（因为可能已被修改）
        uint _totalSupply = totalSupply;

        if (_totalSupply == 0) {
            // 首次添加流动性：
            // 使用几何平均 sqrt(amount0 * amount1) 作为流动性数量
            // 减去 MINIMUM_LIQUIDITY 永久锁定，防止小金额操纵
            liquidity = Math.sqrt(amount0.mul(amount1)).sub(MINIMUM_LIQUIDITY);
            _mint(address(0), MINIMUM_LIQUIDITY); // 永久锁定到零地址
        } else {
            // 非首次添加：按比例分配
            // 使用 min 确保 LP 按池子当前比例添加，不接受不利的汇率
            liquidity = Math.min(
                amount0.mul(_totalSupply) / _reserve0,
                amount1.mul(_totalSupply) / _reserve1
            );
        }

        require(liquidity > 0, 'UniswapV2: INSUFFICIENT_LIQUIDITY_MINTED');

        // 铸造 LP Token
        _mint(to, liquidity);

        // 更新储备量到最新余额
        _update(balance0, balance1, _reserve0, _reserve1);

        // 如果协议费用开启，更新 kLast
        if (feeOn) kLast = uint(reserve0).mul(reserve1);

        emit Mint(msg.sender, amount0, amount1);
    }

    // ============ 移除流动性 (Burn) ============

    /**
     * @dev 移除流动性，销毁 LP Token 并返回底层资产
     *
     * 工作流程：
     * 1. 获取当前状态
     * 2. 计算协议费用
     * 3. 按 LP Token 比例计算应返回的 token0 和 token1
     * 4. 销毁 LP Token
     * 5. 转账底层资产给用户
     * 6. 更新储备量
     *
     * 使用余额而非储备量计算返还金额：
     * - amount0 = liquidity * balance0 / totalSupply
     * - 使用余额而非储备量，可以包含因为手续费而增加的余额
     * - 这确保 LP 能获得他们应得的全部份额（包括交易手续费）
     * - 同时也包含了任何人直接转入的 token（虽然通常不应该发生）
     *
     * @param to 接收赎回代币的地址
     * @return amount0 返回的 token0 数量
     * @return amount1 返回的 token1 数量
     */
    function burn(address to) external lock returns (uint amount0, uint amount1) {
        (uint112 _reserve0, uint112 _reserve1,) = getReserves();
        address _token0 = token0;
        address _token1 = token1;

        // 获取当前实际余额
        uint balance0 = IERC20(_token0).balanceOf(address(this));
        uint balance1 = IERC20(_token1).balanceOf(address(this));

        // Pair 合约自己持有的 LP Token 数量（由 Router 转入）
        uint liquidity = balanceOf[address(this)];

        // 计算协议费用
        bool feeOn = _mintFee(_reserve0, _reserve1);
        uint _totalSupply = totalSupply;

        // 按比例计算返回的代币数量
        // 使用余额而非储备量：余额包含了累计的手续费
        amount0 = liquidity.mul(balance0) / _totalSupply;
        amount1 = liquidity.mul(balance1) / _totalSupply;

        require(amount0 > 0 && amount1 > 0, 'UniswapV2: INSUFFICIENT_LIQUIDITY_BURNED');

        // 销毁 LP Token（从 Pair 合约地址）
        _burn(address(this), liquidity);

        // 转账底层资产
        _safeTransfer(_token0, to, amount0);
        _safeTransfer(_token1, to, amount1);

        // 更新余额
        balance0 = IERC20(_token0).balanceOf(address(this));
        balance1 = IERC20(_token1).balanceOf(address(this));

        // 更新储备量
        _update(balance0, balance1, _reserve0, _reserve1);

        if (feeOn) kLast = uint(reserve0).mul(reserve1);

        emit Burn(msg.sender, amount0, amount1, to);
    }

    // ============ 交易 (Swap) ============

    /**
     * @dev 交换代币 —— Uniswap V2 最核心的函数
     *
     * 工作流程：
     * 1. 检查输出金额是否有效
     * 2. 检查是否有足够流动性
     * 3. 乐观转账：先将输出代币转给用户
     * 4. 如果 data 非空，回调用户的 uniswapV2Call（闪电贷功能）
     * 5. 检查输入金额是否满足恒定乘积约束
     * 6. 更新储备量
     *
     * 恒定乘积检查（K 值检查）：
     * - balance0Adjusted * balance1Adjusted >= reserve0 * reserve1 * 1000^2
     * - balanceAdjusted = balance * 1000 - amountIn * 3
     * - 即：(balance0 * 1000 - amount0In * 3) * (balance1 * 1000 - amount1In * 3) >= reserve0 * reserve1 * 1000^2
     * - 0.3% 手续费体现在 amountIn * 3 / (balance * 1000) 中
     *
     * 手续费数学：
     * - 每笔交易收取输入金额的 0.3% 作为手续费
     * - 手续费保留在池子中，由 LP 按比例共享
     * - amountIn * 3 / (balance * 1000) = 0.3%
     *
     * @param amount0Out 要输出的 token0 数量（0 表示不输出 token0）
     * @param amount1Out 要输出的 token1 数量（0 表示不输出 token1）
     * @param to 接收输出代币的地址
     * @param data 闪电贷回调数据（空字节表示非闪电贷交易）
     */
    function swap(uint amount0Out, uint amount1Out, address to, bytes calldata data) external lock {
        // 至少要有一个输出
        require(amount0Out > 0 || amount1Out > 0, 'UniswapV2: INSUFFICIENT_OUTPUT_AMOUNT');

        (uint112 _reserve0, uint112 _reserve1,) = getReserves();

        // 输出不能超过储备量
        require(amount0Out < _reserve0 && amount1Out < _reserve1, 'UniswapV2: INSUFFICIENT_LIQUIDITY');

        uint balance0;
        uint balance1;
        {
            // 作用域：避免 stack too deep 错误
            address _token0 = token0;
            address _token1 = token1;

            // 输出地址不能是 token 地址（会导致余额计算混乱）
            require(to != _token0 && to != _token1, 'UniswapV2: INVALID_TO');

            // 乐观转账：先将代币转出
            if (amount0Out > 0) _safeTransfer(_token0, to, amount0Out);
            if (amount1Out > 0) _safeTransfer(_token1, to, amount1Out);

            // 闪电贷回调：如果 data 非空，调用接收者的 uniswapV2Call
            // 接收者必须在此回调中归还借出的代币（或支付等值的另一种代币）
            if (data.length > 0) IUniswapV2Callee(to).uniswapV2Call(msg.sender, amount0Out, amount1Out, data);

            // 获取转账后的实际余额
            balance0 = IERC20(_token0).balanceOf(address(this));
            balance1 = IERC20(_token1).balanceOf(address(this));
        }

        // 计算实际输入金额
        // amountIn = balanceAfter - (reserveBefore - amountOutBefore)
        // 即：当前余额 - (原储备量 - 已转出量) = 实际转入的量
        uint amount0In = balance0 > _reserve0 - amount0Out ? balance0 - (_reserve0 - amount0Out) : 0;
        uint amount1In = balance1 > _reserve1 - amount1Out ? balance1 - (_reserve1 - amount1Out) : 0;

        // 必须至少有一个输入（否则就是无成本的套利，不应允许）
        require(amount0In > 0 || amount1In > 0, 'UniswapV2: INSUFFICIENT_INPUT_AMOUNT');

        {
            // K 值检查：扣除 0.3% 手续费后仍满足恒定乘积
            // balanceAdjusted = balance * 1000 - amountIn * 3
            // 乘以 1000 是因为手续费为 0.3% = 3/1000
            uint balance0Adjusted = balance0.mul(1000).sub(amount0In.mul(3));
            uint balance1Adjusted = balance1.mul(1000).sub(amount1In.mul(3));

            // 恒定乘积约束：x' * y' >= x * y（考虑手续费）
            // 即 (adjusted0/1000) * (adjusted1/1000) >= (_reserve0) * (_reserve1)
            // 等价于 adjusted0 * adjusted1 >= _reserve0 * _reserve1 * 1000^2
            require(
                balance0Adjusted.mul(balance1Adjusted) >= uint(_reserve0).mul(_reserve1).mul(1000**2),
                'UniswapV2: K'
            );
        }

        // 更新储备量到最新余额
        _update(balance0, balance1, _reserve0, _reserve1);

        emit Swap(msg.sender, amount0In, amount1In, amount0Out, amount1Out, to);
    }

    // ============ 储备量同步 ============

    /**
     * @dev skim：将多余的代币转出
     *
     * 使用场景：
     * - 有人直接向 Pair 合约转账（而非通过 swap/mint），导致储备量和余额不一致
     * - 调用 skim 可以取出超出储备量的部分
     * - 通常由套利机器人调用，收取 MEV 利润
     *
     * 安全说明：
     * - 不是安全漏洞，因为储备量是协议的状态，余额是实际持有
     * - 任何人发送代币到 Pair 地址是捐赠行为，无法取回
     * - skim 只是允许他人取走 "多余" 的余额
     */
    function skim(address to) external lock {
        address _token0 = token0;
        address _token1 = token1;
        _safeTransfer(_token0, to, IERC20(_token0).balanceOf(address(this)).sub(reserve0));
        _safeTransfer(_token1, to, IERC20(_token1).balanceOf(address(this)).sub(reserve1));
    }

    /**
     * @dev sync：将储备量同步到实际余额
     *
     * 使用场景：
     * - 当有人直接转账到 Pair 合约后，储备量与实际余额不一致
     * - 调用 sync 将储备量更新为当前余额
     * - 之后通过 skim 取出差额是一种套利策略
     *
     * 实际上 sync + skim 是 Uniswap V2 套利机器人的标准操作：
     * 1. sync() 更新储备量
     * 2. skim() 取出多余代币
     */
    function sync() external lock {
        _update(
            IERC20(token0).balanceOf(address(this)),
            IERC20(token1).balanceOf(address(this)),
            reserve0,
            reserve1
        );
    }
}
