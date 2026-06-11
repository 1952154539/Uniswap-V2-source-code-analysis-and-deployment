# Uniswap V2 源码分析与本地部署

<p align="center">
  <img src="https://img.shields.io/badge/Solidity-0.8.20-blue?logo=solidity" alt="Solidity" />
  <img src="https://img.shields.io/badge/Foundry-1.7.1-orange?logo=ethereum" alt="Foundry" />
  <img src="https://img.shields.io/badge/Tests-7%2F7%20passed-green" alt="Tests" />
  <img src="https://img.shields.io/badge/License-MIT-yellow" alt="License" />
</p>

> 深入理解 DeFi 基石 —— 对 Uniswap V2 核心及周边合约的逐行源码注释、本地编译部署与完整测试。 为 DeFi 深入学习打下基础。

---

## 目录

- [项目背景](#项目背景)
- [快速开始](#快速开始)
- [合约架构](#合约架构)
- [核心概念](#核心概念)
- [本地部署](#本地部署)
- [测试](#测试)
- [代码解读清单](#代码解读清单)
- [重要提示：init_code_hash](#重要提示init_code_hash)
- [参考链接](#参考链接)

---

## 项目背景

Uniswap V2 是以太坊上最重要的去中心化交易协议（DEX）之一。它开创性地使用 **恒定乘积做市商（Constant Product AMM）** 模型，为 DeFi 生态奠定了基础。尽管 Uniswap V3、V4 已相继推出，V2 依然是所有 AMM 协议的理论基石，其代码简洁优雅，是学习 Solidity 和 DeFi 开发的最佳教材。

本项目对 Uniswap V2 的全部核心及周边合约进行了逐行中文注释，适配 Solidity 0.8.x 编译器，并提供了完整的 Foundry 工程用于本地编译、部署和测试。

**适用人群**：
- 想深入理解 DeFi / AMM 原理的区块链开发者
- 准备学习 Uniswap V3 / V4 的学生
- 需要搭建本地 DEX 开发环境的项目团队

**核心内容**：
- 所有核心合约的详细逐行中文注释（覆盖函数原理、参数说明、架构设计）
- 适配 Solidity 0.8.x 的可编译版本（使用 `unchecked` 保留原始溢出语义）
- 一键本地部署脚本（自动计算 `init_code_hash`）
- 7 个单元测试，覆盖创建交易对、添加/移除流动性、代币交换、K 值不变性等
- [深度分析文章](./ARTICLE.md)：从第一性原理出发的 AMM 数学推导与代码解读

---

## 快速开始

### 环境要求

| 工具 | 版本 | 说明 |
|------|------|------|
| [Foundry](https://book.getfoundry.sh/getting-started/installation) | >= 1.7.0 | 编译、测试、部署框架 |
| Solidity | 0.8.20 | 编译器（Foundry 内置） |

```bash
# 克隆仓库
git clone git@github.com:1952154539/Uniswap-V2-source-code-analysis-and-deployment.git
cd Uniswap-V2-source-code-analysis-and-deployment

# 安装依赖（forge-std）
forge install

# 编译
forge build

# 运行测试
forge test -vvv

# 查看 Gas 报告
forge test --gas-report
```

输出示例：
```
Ran 7 tests for test/UniswapV2Test.t.sol:UniswapV2Test
[PASS] test_AddLiquidity()        (gas: ~2,202,327)
[PASS] test_CreatePair()          (gas: ~1,947,404)
[PASS] test_ETHWrapper()          (gas: ~28,940)
[PASS] test_KInvariant()          (gas: ~2,269,640)
[PASS] test_PairFor()             (gas: ~1,942,014)
[PASS] test_RemoveLiquidity()     (gas: ~2,257,758)
[PASS] test_Swap()                (gas: ~2,272,554)
Suite result: ok. 7 passed; 0 failed; 0 skipped
```

---

## 合约架构

Uniswap V2 的设计遵循 **核心-周边（Core-Periphery）** 分离原则：

- **Core**：不可升级的精简核心，只包含 AMM 最本质的逻辑
- **Periphery**：用户友好的交互层，封装了复杂的多步操作

```
src/
├── core/                                    # === 核心合约 ===
│   │
│   ├── UniswapV2ERC20.sol                  # LP Token 实现
│   │   ├── ERC20 标准接口（name/symbol/decimals/totalSupply/balanceOf/allowance）
│   │   ├── EIP-2612 Permit 离线签名授权
│   │   ├── transferFrom 的 gas 优化（无限额授权不扣减）
│   │   └── 内部 _mint/_burn/_transfer 仅供子合约 Pair 调用
│   │
│   ├── UniswapV2Factory.sol                # 工厂合约
│   │   ├── CREATE2 确定性部署 Pair 合约
│   │   ├── getPair 双向映射（token0→token1 和 token1→token0）
│   │   ├── allPairs 全局注册表
│   │   └── 协议费用管理（feeTo / feeToSetter）
│   │
│   ├── UniswapV2Pair.sol                   # 交易对合约（AMM 核心）
│   │   ├── mint()    — 添加流动性，铸造 LP Token
│   │   ├── burn()    — 移除流动性，销毁 LP Token 并返还底层资产
│   │   ├── swap()    — 代币交换（含闪电贷支持）
│   │   ├── sync()    — 储备量与余额同步
│   │   ├── skim()    — 提取超出储备量的多余代币
│   │   ├── _update() — 更新储备量 + TWAP 价格累积器
│   │   ├── _mintFee()— 协议费用计算（1/6 手续费）
│   │   └── 重入锁、乐观转账、K 值验证
│   │
│   ├── interfaces/                          # 核心接口
│   │   ├── IUniswapV2ERC20.sol
│   │   ├── IUniswapV2Factory.sol
│   │   ├── IUniswapV2Pair.sol
│   │   ├── IUniswapV2Callee.sol
│   │   └── IERC20.sol
│   │
│   └── libraries/                           # 核心数学库
│       ├── Math.sol         — min() 和巴比伦 sqrt() 算法
│       ├── SafeMath.sol     — 安全的加减乘（含溢出检查）
│       └── UQ112x112.sol    — 224 位定点数（用于 TWAP 价格精度）
│
└── periphery/                               # === 周边合约 ===
    │
    ├── UniswapV2Router02.sol                # 路由器（用户入口）
    │   ├── addLiquidity / addLiquidityETH
    │   ├── removeLiquidity / removeLiquidityETH
    │   ├── swapExactTokensForTokens / swapTokensForExactTokens
    │   ├── swapExactETHForTokens / swapTokensForExactETH / swapExactTokensForETH / swapETHForExactTokens
    │   ├── 支持 Fee-On-Transfer 代币的变体函数
    │   └── Permit 签名的流动性操作
    │
    ├── WETH9.sol                            # 包装以太币（Wrap/Unwrap）
    │
    ├── interfaces/                           # 周边接口
    │   ├── IUniswapV2Router01.sol
    │   ├── IUniswapV2Router02.sol
    │   └── IWETH.sol
    │
    └── libraries/                            # 周边库
        ├── UniswapV2Library.sol  — pairFor (CREATE2 地址预计算)、getAmountOut/In（定价公式）、多跳路由
        └── TransferHelper.sol    — ERC20/ETH 安全转账（兼容 USDT 等非标准代币）
```

### 继承关系

```
IUniswapV2ERC20                    IUniswapV2Pair
      ↑                                  ↑
UniswapV2ERC20  ←─────────────── UniswapV2Pair
      ↑                                  ↑
      └──────── IUniswapV2Pair ──────────┘

IUniswapV2Factory
      ↑
UniswapV2Factory  ─── CREATE2 ───→  UniswapV2Pair

IUniswapV2Router02
      ↑
UniswapV2Router02 ─── 调用 ───→ Factory / Pair / WETH
```

---

## 核心概念

### 恒定乘积 AMM：x * y = k

这是 Uniswap V2 的所有逻辑基础。池子中两种代币的储备量之积在单笔交易中保持恒定（实际中 k 只增不减，因为手续费留在池中）。

```
x = reserve0   (token0 储备量)
y = reserve1   (token1 储备量)
k = x * y      (恒定乘积)
```

### 定价公式

当用户用 `dx` 个 token0 换取 `dy` 个 token1 时，扣除 0.3% 手续费：

```solidity
// getAmountOut: 给定输入，计算最大输出
amountOut = (amountIn * 997 * reserveOut) / (reserveIn * 1000 + amountIn * 997)

// getAmountIn: 给定输出，计算最小输入（+1 向上取整）
amountIn = (reserveIn * amountOut * 1000) / ((reserveOut - amountOut) * 997) + 1
```

### 流动性代币（LP Token）

- **首次添加**：`liquidity = sqrt(amount0 * amount1) - MINIMUM_LIQUIDITY`（锁定 1000 wei 到零地址）
- **非首次**：`liquidity = min(amount0 * totalSupply / reserve0, amount1 * totalSupply / reserve1)`

### 价格预言机（TWAP）

Uniswap V2 内置时间加权平均价格预言机，使用 UQ112x112 定点数保证精度：

```solidity
price0CumulativeLast += price(token0) * timeElapsed  // 每次 _update() 累加
```

外部计算 TWAP：
```
price = (cumulativeLast_t2 - cumulativeLast_t1) / (timestamp_t2 - timestamp_t1)
```

### 协议费用

从交易手续费的 1/6 中抽取，仅当 `feeTo != address(0)` 时生效：

```solidity
liquidity = totalSupply * (sqrt(K_new) - sqrt(K_last)) / (5 * sqrt(K_new) + sqrt(K_last))
```

### 闪电贷（Flash Swap）

`swap()` 函数支持零成本借贷——用户可以借出代币，只要在同笔交易的回调函数 `uniswapV2Call()` 中归还即可。

### CREATE2 地址预计算

通过 `UniswapV2Library.pairFor()` 可以纯本地计算 Pair 地址，无需链上查询，大幅节省 gas：

```solidity
pair = address(uint160(uint256(keccak256(abi.encodePacked(
    hex'ff',           // CREATE2 前缀
    factory,           // 部署者
    keccak256(abi.encodePacked(token0, token1)),  // salt
    init_code_hash     // Pair 合约 creation bytecode 哈希
)))));
```

---

## 本地部署

### 1. 启动本地链

```bash
# 终端 1
anvil
```

### 2. 部署合约

```bash
# 终端 2
forge script script/DeployUniswapV2.s.sol --rpc-url http://localhost:8545 --broadcast
```

### 3. 部署输出

部署脚本会依次部署并输出以下信息：

```
=== Deployment Summary ===
WETH9:               0x5FbDB2315678afecb367f032d93F642f64180aa3
UniswapV2Factory:    0xe7f1725E7734CE288F8367e1Bb143E90bb3F0512
UniswapV2Router02:   0x9fE46736679d2D9a65F0992F2272dE9f3c7fa6e0

=== INIT CODE HASH (CRITICAL) ===
0xdfa9ecf0780cc8bb93507f8ce5f8b7c6e6ca9f4df3b2a35e082652c214c27eac
```

### 4. 与部署的合约交互

```bash
# 测试 Factory
cast call 0xe7f1725E7734CE288F8367e1Bb143E90bb3F0512 "allPairsLength()" --rpc-url http://localhost:8545

# 测试 WETH
cast send 0x5FbDB2315678afecb367f032d93F642f64180aa3 "deposit()" --value 1ether --rpc-url http://localhost:8545 --private-key <anvil_private_key>
```

---

## 测试

### 测试覆盖

| 测试用例 | 覆盖功能 | Gas 消耗 |
|---------|---------|---------|
| `test_CreatePair` | Factory 创建 Pair、token 排序、双向映射、allPairs | ~1,947,404 |
| `test_PairFor` | pairFor 地址预计算与 CREATE2 匹配验证 | ~1,942,014 |
| `test_AddLiquidity` | 首次添加流动性、LP Token 铸造 | ~2,202,327 |
| `test_Swap` | tokenA → tokenB 交换、getAmountsOut 计算 | ~2,272,554 |
| `test_RemoveLiquidity` | LP Token 销毁、底层资产返还 | ~2,257,758 |
| `test_KInvariant` | 交换后 K 值不减少 | ~2,269,640 |
| `test_ETHWrapper` | WETH 存款和取款 | ~28,940 |

### 运行特定测试

```bash
# 运行所有测试（详细输出）
forge test -vvv

# 运行特定测试
forge test --match-test test_Swap -vvv

# Gas 报告
forge test --gas-report
```

---

## 代码解读清单

阅读本文档和源码时，建议按以下顺序：

| 步骤 | 文件 | 关注重点 | 预计时间 |
|------|------|---------|---------|
| 1 | [ARTICLE.md](./ARTICLE.md) | AMM 数学原理、架构总览 | 30 min |
| 2 | `core/libraries/Math.sol` | 巴比伦 sqrt 算法 | 5 min |
| 3 | `core/libraries/UQ112x112.sol` | 定点数编码/除法 | 5 min |
| 4 | `core/UniswapV2ERC20.sol` | LP Token + EIP-2612 Permit | 15 min |
| 5 | `core/UniswapV2Factory.sol` | CREATE2 原理、salt 计算 | 10 min |
| 6 | `core/UniswapV2Pair.sol` | **重点**：mint/burn/swap/TWAP/协议费 | 45 min |
| 7 | `periphery/libraries/UniswapV2Library.sol` | pairFor、getAmountOut/In、多跳路由 | 15 min |
| 8 | `periphery/UniswapV2Router02.sol` | 用户入口、添加/移除流动性、WETH 处理 | 20 min |
| 9 | `test/UniswapV2Test.t.sol` | 端到端流程验证 | 10 min |
| 10 | `script/DeployUniswapV2.s.sol` | 部署流程 | 5 min |

**总计约 2.5~3 小时**即可完整理解 Uniswap V2。

---

## 重要提示：init_code_hash

> ⚠️ **如果你更换了 Solidity 编译器版本或修改了 Pair 合约代码，`init_code_hash` 会变化！**

`init_code_hash` 是 `UniswapV2Pair` 合约的 `creation bytecode` 的 `keccak256` 哈希值，硬编码在 `UniswapV2Library.pairFor()` 中用于本地计算 Pair 的 CREATE2 地址。

**验证方法**：

```bash
# 部署脚本会自动计算并输出实际的 init_code_hash
forge script script/DeployUniswapV2.s.sol --rpc-url http://localhost:8545 --broadcast

# 或者在测试中验证
forge test --match-test test_PairFor -vvv
```

如果输出的 hash 与库中不一致，更新 `UniswapV2Library.sol` 第 88 行的 `hex'...'` 值，然后重新编译：

```bash
forge build
```

| 版本 | init_code_hash |
|------|---------------|
| 原始 Uniswap V2 (solc 0.5.16) | `0x96e8ac4277198ff8b6f785478aa9a39f403cb768dd02cbee326c3e7da348845f` |
| 本项目 (solc 0.8.20) | `0xdfa9ecf0780cc8bb93507f8ce5f8b7c6e6ca9f4df3b2a35e082652c214c27eac` |

---

## 参考链接

| 资源 | 链接 |
|------|------|
| 本项目仓库 | [github.com/1952154539/Uniswap-V2-source-code-analysis-and-deployment](https://github.com/1952154539/Uniswap-V2-source-code-analysis-and-deployment) |
| 深度分析文章 | [ARTICLE.md](./ARTICLE.md) |
| Uniswap V2 Core 原版 | [github.com/Uniswap/v2-core](https://github.com/Uniswap/v2-core) |
| Uniswap V2 Periphery 原版 | [github.com/Uniswap/v2-periphery](https://github.com/Uniswap/v2-periphery) |
| Uniswap V2 白皮书 | [uniswap.org/whitepaper.pdf](https://uniswap.org/whitepaper.pdf) |
| Foundry 文档 | [book.getfoundry.sh](https://book.getfoundry.sh/) |

---

## License

MIT License — 详见源文件中的 License 声明。

本项目代码基于 [Uniswap/v2-core](https://github.com/Uniswap/v2-core) 和 [Uniswap/v2-periphery](https://github.com/Uniswap/v2-periphery) 进行分析和注释，原始合约版权归 Uniswap 团队所有。
