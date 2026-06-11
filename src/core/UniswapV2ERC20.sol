pragma solidity ^0.8.0;

import './interfaces/IUniswapV2ERC20.sol';
import './libraries/SafeMath.sol';

/**
 * @title UniswapV2ERC20
 * @dev Uniswap V2 的 LP Token（流动性代币）合约
 *
 * 核心功能：
 * 1. 实现 ERC20 标准代币接口，LP Token 是标准的 ERC20 代币
 * 2. 实现 EIP-2612 Permit 功能，支持离线签名授权，用户无需先 approve 再调用合约
 *
 * 架构说明：
 * - 此合约是 UniswapV2Pair 的父合约
 * - UniswapV2Pair 继承此合约，因此每个交易对本身就是 LP Token
 * - 这种设计使得每个交易对合约地址就是其 LP Token 地址，简化了架构
 *
 * EIP-2612 Permit 原理：
 * - 用户对授权信息进行离线签名
 * - 第三方（如 Router）携带签名调用 permit() 函数
 * - 合约验证签名后完成授权
 * - 这减少了用户的两步操作（approve + 实际调用）为一步
 * - 用户无需持有 ETH 来支付 approve 的 gas 费
 */
contract UniswapV2ERC20 is IUniswapV2ERC20 {
    using SafeMath for uint;

    // ============ ERC20 基础状态变量 ============

    string public constant name = 'Uniswap V2';
    string public constant symbol = 'UNI-V2';
    uint8 public constant decimals = 18;
    uint  public totalSupply;
    mapping(address => uint) public balanceOf;
    mapping(address => mapping(address => uint)) public allowance;

    // ============ EIP-712 / EIP-2612 Permit 相关状态变量 ============

    // EIP-712 域名分隔符，用于防止跨链重放攻击
    // 包含合约名称、版本、链ID、合约地址
    bytes32 public DOMAIN_SEPARATOR;

    // Permit 的类型哈希，EIP-712 标准格式
    // keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)");
    bytes32 public constant PERMIT_TYPEHASH = 0x6e71edae12b1b97f4d1f60370fef10105fa2faae0126114a169c64845d6126c9;

    // 每个地址的 nonce，用于防止签名重放
    // 每次签名使用后自增，确保同一条签名不能被重复使用
    mapping(address => uint) public nonces;

    // ============ 事件 ============

    /**
     * @dev 构造函数
     *
     * 初始化 EIP-712 的 DOMAIN_SEPARATOR:
     * - 使用 inline assembly 获取当前链的 chainId
     * - DOMAIN_SEPARATOR 将链ID和合约地址绑定，防止一条链上的签名在另一条链上被重放
     * - 版本号固定为 "1"
     */
    constructor() {
        uint chainId;
        assembly {
            chainId := chainid()
        }
        DOMAIN_SEPARATOR = keccak256(
            abi.encode(
                keccak256('EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)'),
                keccak256(bytes(name)),
                keccak256(bytes('1')),
                chainId,
                address(this)
            )
        );
    }

    // ============ 内部铸造/销毁/转账/授权函数 ============

    /**
     * @dev 内部铸造函数（只有子合约 UniswapV2Pair 调用）
     * @param to 接收 LP Token 的地址
     * @param value 铸造的 LP Token 数量
     *
     * 调用场景：
     * - mint(): 用户添加流动性时，铸造 LP Token 给用户
     * - 协议费用：铸造 LP Token 给 feeTo 地址
     * - 首次流动性：铸造 MINIMUM_LIQUIDITY 到零地址（永久锁定）
     */
    function _mint(address to, uint value) internal {
        totalSupply = totalSupply.add(value);
        balanceOf[to] = balanceOf[to].add(value);
        emit Transfer(address(0), to, value); // 从零地址铸造，符合 ERC20 标准
    }

    /**
     * @dev 内部销毁函数（只有子合约 UniswapV2Pair 调用）
     * @param from 销毁 LP Token 的地址
     * @param value 销毁的 LP Token 数量
     *
     * 调用场景：
     * - burn(): 用户移除流动性时，销毁 LP Token
     */
    function _burn(address from, uint value) internal {
        balanceOf[from] = balanceOf[from].sub(value);
        totalSupply = totalSupply.sub(value);
        emit Transfer(from, address(0), value); // 转移到零地址即销毁
    }

    /**
     * @dev 内部授权函数
     */
    function _approve(address owner, address spender, uint value) private {
        allowance[owner][spender] = value;
        emit Approval(owner, spender, value);
    }

    /**
     * @dev 内部转账函数
     */
    function _transfer(address from, address to, uint value) private {
        balanceOf[from] = balanceOf[from].sub(value);
        balanceOf[to] = balanceOf[to].add(value);
        emit Transfer(from, to, value);
    }

    // ============ ERC20 外部接口 ============

    function approve(address spender, uint value) external override returns (bool) {
        _approve(msg.sender, spender, value);
        return true;
    }

    function transfer(address to, uint value) external override returns (bool) {
        _transfer(msg.sender, to, value);
        return true;
    }

    /**
     * @dev transferFrom 实现
     *
     * 优化的授权无限额检查：
     * - 如果 allowance == type(uint256).max（即最大值），视为无限授权，不扣减
     * - 这是与 UniswapV2Router02 配合使用的 gas 优化
     * - Router 每次调用前会先 approve(type(uint256).max)，之后 transferFrom 就只需扣减一次（或不扣减）
     * - 注意：这不会减少安全事件中的损失，但大幅减少了用户的 gas 消耗
     */
    function transferFrom(address from, address to, uint value) external override returns (bool) {
        if (allowance[from][msg.sender] != type(uint256).max) {
            allowance[from][msg.sender] = allowance[from][msg.sender].sub(value);
        }
        _transfer(from, to, value);
        return true;
    }

    // ============ EIP-2612 Permit 实现 ============

    /**
     * @dev EIP-2612 Permit 函数
     *
     * 允许用户通过离线签名来授权第三方花费其代币，无需先发送 approve 交易
     *
     * 工作流程：
     * 1. 用户离线对 (owner, spender, value, nonce, deadline) 进行签名
     * 2. 第三方（如 Router）调用此函数，传入签名参数
     * 3. 合约恢复出签名者地址，验证其身份
     * 4. 验证通过后，直接设置 allowance
     *
     * @param owner 代币所有者地址
     * @param spender 被授权者地址
     * @param value 授权金额
     * @param deadline 签名过期时间
     * @param v ECDSA 签名的 v 分量
     * @param r ECDSA 签名的 r 分量
     * @param s ECDSA 签名的 s 分量
     *
     * 安全机制：
     * - deadline 检查：防止过期签名被使用
     * - nonce 递增：每次签名消耗一个 nonce，防止重放
     * - EIP-712 格式：使用 \x19\x01 前缀 + DOMAIN_SEPARATOR 防止跨链/跨合约重放
     * - ecrecover 恢复：从签名中恢复出签名者地址
     */
    function permit(address owner, address spender, uint value, uint deadline, uint8 v, bytes32 r, bytes32 s) external override {
        // 检查签名是否过期
        require(deadline >= block.timestamp, 'UniswapV2: EXPIRED');

        // 构建 EIP-712 签名的消息摘要
        // \x19\x01 是 EIP-191 签名前缀：\x19 = "Ethereum Signed Message", \x01 = EIP-712 版本
        bytes32 digest = keccak256(
            abi.encodePacked(
                '\x19\x01',
                DOMAIN_SEPARATOR,
                keccak256(abi.encode(PERMIT_TYPEHASH, owner, spender, value, nonces[owner]++, deadline))
            )
        );

        // ecrecover 从签名和摘要中恢复出签名者地址
        // 这是 EVM 预编译合约，gas 成本较低
        address recoveredAddress = ecrecover(digest, v, r, s);

        // 验证：恢复的地址不能是零地址，且必须匹配 owner
        require(recoveredAddress != address(0) && recoveredAddress == owner, 'UniswapV2: INVALID_SIGNATURE');

        // 验证通过，设置授权
        _approve(owner, spender, value);
    }
}
