# Uniswap V2 源码分析与本地部署

> 深入理解 DeFi 基石 —— Uniswap V2 的完整源码注释、本地部署与测试

## 项目概述

本项目对 Uniswap V2 的核心及周边合约进行了逐行注释分析，并提供了完整的 Foundry 工程用于本地编译、部署和测试。

**核心内容：**
- 所有核心合约的详细中文注释
- 适配 Solidity 0.8.x 的可编译版本
- 一键本地部署脚本
- 完整的单元测试套件
- 深度分析文章 [ARTICLE.md](./ARTICLE.md)

## 合约架构

```
src/
├── core/                          # 核心合约
│   ├── UniswapV2ERC20.sol        # LP Token (含 EIP-2612 Permit)
│   ├── UniswapV2Factory.sol      # 工厂 (CREATE2 部署 Pair)
│   ├── UniswapV2Pair.sol         # 交易对 (AMM 核心逻辑)
│   ├── interfaces/
│   │   ├── IUniswapV2ERC20.sol
│   │   ├── IUniswapV2Factory.sol
│   │   ├── IUniswapV2Pair.sol
│   │   ├── IUniswapV2Callee.sol
│   │   └── IERC20.sol
│   └── libraries/
│       ├── Math.sol              # 巴比伦平方根算法
│       ├── SafeMath.sol          # 安全数学运算
│       └── UQ112x112.sol         # 定点数 (价格预言机)
│
└── periphery/                     # 周边合约
    ├── UniswapV2Router02.sol     # 用户交互路由
    ├── WETH9.sol                 # 包装以太币
    ├── interfaces/
    │   ├── IUniswapV2Router01.sol
    │   ├── IUniswapV2Router02.sol
    │   └── IWETH.sol
    └── libraries/
        ├── UniswapV2Library.sol  # 地址计算 & 价格公式
        └── TransferHelper.sol    # ERC20/ETH 安全转账
```

## 快速开始

### 前置要求

- [Foundry](https://book.getfoundry.sh/getting-started/installation)

### 编译

```bash
forge build
```

### 测试

```bash
forge test -vvv
```

### 本地部署

```bash
# 终端 1: 启动本地链
anvil

# 终端 2: 部署合约
forge script script/DeployUniswapV2.s.sol --rpc-url http://localhost:8545 --broadcast
```

部署脚本会输出：
- WETH9 地址
- UniswapV2Factory 地址
- UniswapV2Router02 地址
- **init_code_hash**（需要更新到 UniswapV2Library.sol）

### 重要：init_code_hash

`UniswapV2Library.sol` 的 `pairFor()` 函数使用 `init_code_hash` 来本地计算 Pair 地址。这个 hash 是 Pair 合约 creation bytecode 的 keccak256 哈希值。

**如果编译器版本不同，init_code_hash 会变化！** 部署后必须将实际输出的 hash 更新到库文件中，否则 Router 将无法正确找到 Pair 地址。

## 核心概念

### 恒定乘积 AMM
```
x * y = k
```
- x = reserve0 (token0 储备量)
- y = reserve1 (token1 储备量)
- 每次交易后 k 只增不减（手续费留在池中）

### 定价公式
```
amountOut = (amountIn * 997 * reserveOut) / (reserveIn * 1000 + amountIn * 997)
```
- 0.3% 手续费 = 每笔交易扣除 3/1000

### CREATE2 地址预计算
Pair 合约地址可以纯本地计算，无需链上查询：
```
address = keccak256(0xff + factory + salt + init_code_hash)[12:]
```

## 学习资源

- [深度分析文章](./ARTICLE.md) - Uniswap V2 原理与代码解读
- 合约源码注释 - 每个函数都有详细的中文注释
- 测试文件 - `test/UniswapV2Test.t.sol` 包含 7 个核心测试用例

## License

MIT
