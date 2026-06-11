# Uniswap V2 源码深度解析：从零理解 DeFi 基石

> 作者：区块链开发者 | 2026年6月

---

## 一、前言：为什么学习 Uniswap V2？

Uniswap V2 是以太坊 DeFi 生态最重要的基础设施之一。尽管 Uniswap V3 和 V4 已经推出，但 V2 的设计思想——恒定乘积做市商（Constant Product AMM）——仍然是所有 AMM 的基础。理解 V2 不仅是为了看懂代码，更是为了：

- 理解 DeFi 的核心交易机制
- 为学习 V3 的集中流动性打好基础
- 掌握 Solidity 高级技巧（CREATE2、Assembly、Gas 优化）
- 能够在任何 EVM 链上部署自己的 DEX

本文将从第一性原理出发，逐行解析 Uniswap V2 的核心合约源码。

---

## 二、AMM 的数学原理

### 2.1 恒定乘积公式

Uniswap V2 的核心只有一个公式：

```
x * y = k
```

- `x` = 池子中 token0 的数量（reserve0）
- `y` = 池子中 token1 的数量（reserve1）
- `k` = 恒定乘积

**定价原理**：当用户用 dx 个 token0 换取 dy 个 token1 时，池子状态从 (x, y) 变为 (x+dx, y-dy)，且必须满足：

```
(x + dx) * (y - dy) = x * y
```

解得：
```
dy = y * dx / (x + dx)
```

### 2.2 手续费模型

Uniswap V2 收取 0.3% 的手续费，即只有 `0.997 * dx` 进入池子。实际公式为：

```
(x + 0.997 * dx) * (y - dy) = x * y
```

解得：
```
dy = 0.997 * dx * y / (x + 0.997 * dx)
```

在 `getAmountOut` 函数中，这个公式被编码为：

```solidity
amountOut = (amountIn * 997 * reserveOut) / (reserveIn * 1000 + amountIn * 997)
```

### 2.3 为什么 K 只增不减？

由于手续费留在池子中，每次交易后：
```
k_new = (x + 0.997*dx) * (y - dy) > x * y = k_old
```

这意味着 LP 的资产在不断增值，激励更多人提供流动性。

---

## 三、核心合约架构

Uniswap V2 的合约架构非常精炼，核心只有三个合约：

```
UniswapV2ERC20  (LP Token 实现)
      ↑
UniswapV2Pair   (交易对核心逻辑)
      ↑
UniswapV2Factory (工厂模式创建交易对)
```

加上周边合约：
```
UniswapV2Library   (链下地址计算、价格查询)
UniswapV2Router02  (用户交互入口)
```

### 3.1 UniswapV2ERC20 —— LP Token 的巧妙设计

**核心设计**：每个交易对合约**本身**就是 LP Token。

这意味着：
- Pair 合约地址 = LP Token 地址
- 不需要额外的 ERC20 合约
- LP Token 的 mint 和 burn 由 Pair 合约内部控制

**EIP-2612 Permit 实现**：

Uniswap V2 是第一个广泛使用 Permit 功能的 DeFi 协议。Permit 允许用户通过离线签名完成 approve，将原本需要两笔交易的操作（approve + 实际调用）合并为一笔：

```
用户流程（传统）：
1. approve(router, amount) → 消耗 gas
2. addLiquidity(...) → 消耗 gas

用户流程（Permit）：
1. 离线签名
2. addLiquidityWithPermit(signature) → 一笔交易完成
```

实现细节：
```solidity
bytes32 digest = keccak256(
    abi.encodePacked(
        '\x19\x01',       // EIP-191 前缀
        DOMAIN_SEPARATOR, // EIP-712 域分隔符
        keccak256(abi.encode(PERMIT_TYPEHASH, owner, spender, value, nonces[owner]++, deadline))
    )
);
address recoveredAddress = ecrecover(digest, v, r, s);
```

### 3.2 UniswapV2Factory —— CREATE2 的精妙应用

Factory 使用 **CREATE2** 操作码创建 Pair 合约，这是 Uniswap V2 最关键的 gas 优化之一。

**CREATE2 vs CREATE**：
- `CREATE`: 地址取决于部署者 + nonce，不可预测
- `CREATE2`: 地址取决于部署者 + salt + init_code_hash，完全确定

```solidity
bytes32 salt = keccak256(abi.encodePacked(token0, token1));
assembly {
    pair := create2(0, add(bytecode, 32), mload(bytecode), salt)
}
```

**为什么 CREATE2 如此重要？**

因为 Router 合约可以通过 `UniswapV2Library.pairFor()` **纯本地计算** Pair 地址，无需链上查询：

```solidity
pair = address(uint160(uint256(keccak256(abi.encodePacked(
    hex'ff',
    factory,
    keccak256(abi.encodePacked(token0, token1)),
    init_code_hash
)))));
```

这节省了大量的 gas（每次交易节省一次 SLOAD）。

### 3.3 UniswapV2Pair —— AMM 的心脏

Pair 合约实现了 Uniswap V2 的全部核心逻辑。让我们深入每个函数。

#### 3.3.1 储备量存储的 Gas 优化

```solidity
uint112 private reserve0;           // 14 字节
uint112 private reserve1;           // 14 字节
uint32  private blockTimestampLast; // 4 字节
// 总计：32 字节 = 1 个存储槽
```

三个变量恰好占满一个 256 位的存储槽，读写只需一次 SSTORE/SLOAD，这是精心设计的 gas 优化。

#### 3.3.2 swap() 函数的乐观转账模式

swap 函数采用"先转出、后验证"的乐观模式：

```solidity
// 1. 先转出代币（乐观执行）
if (amount0Out > 0) _safeTransfer(_token0, to, amount0Out);
if (amount1Out > 0) _safeTransfer(_token1, to, amount1Out);

// 2. 闪电贷回调（如果需要）
if (data.length > 0) IUniswapV2Callee(to).uniswapV2Call(...);

// 3. 获取实际余额
balance0 = IERC20(_token0).balanceOf(address(this));
balance1 = IERC20(_token1).balanceOf(address(this));

// 4. 验证 K 值（扣除 0.3% 手续费后）
uint balance0Adjusted = balance0.mul(1000).sub(amount0In.mul(3));
uint balance1Adjusted = balance1.mul(1000).sub(amount1In.mul(3));
require(
    balance0Adjusted.mul(balance1Adjusted) >= uint(_reserve0).mul(_reserve1).mul(1000**2),
    'UniswapV2: K'
);
```

这种设计使得闪电贷成为可能——用户可以在不预先支付的情况下借出代币，只要在同一笔交易中归还即可。

#### 3.3.3 TWAP 价格预言机

Uniswap V2 内置了时间加权平均价格（TWAP）预言机：

```solidity
price0CumulativeLast += uint(UQ112x112.encode(_reserve1).uqdiv(_reserve0)) * timeElapsed;
price1CumulativeLast += uint(UQ112x112.encode(_reserve0).uqdiv(_reserve1)) * timeElapsed;
```

- 使用 UQ112x112 定点数保证精度
- 时间加权使得单笔交易无法轻易操纵价格
- 价格累积器允许溢出（uint256 回绕），不影响差值计算

**外部使用 TWAP 的方法**：
```
price = (cumulativeLast_2 - cumulativeLast_1) / (timestamp_2 - timestamp_1)
```

#### 3.3.4 协议费用机制

协议费用从交易手续费的 1/6 中抽取：

```solidity
// 协议费用公式
uint numerator = totalSupply.mul(rootK.sub(rootKLast));
uint denominator = rootK.mul(5).add(rootKLast);
uint liquidity = numerator / denominator;
```

数学原理：
- 分母 = 5 * sqrt(K) + sqrt(KLast) ≈ 6 * sqrt(K)
- 分子 = sqrt(K) - sqrt(KLast)
- 费用比例 ≈ 1/6

当 feeTo 设置为非零地址时，协议费用通过铸造额外的 LP Token 给 feeTo 来实现。

#### 3.3.5 重入锁（Reentrancy Lock）

```solidity
uint private unlocked = 1;
modifier lock() {
    require(unlocked == 1, 'UniswapV2: LOCKED');
    unlocked = 0;
    _;
    unlocked = 1;
}
```

这是一个简单但有效的重入保护机制，保护 mint/burn/swap 函数。与 OpenZeppelin 的 ReentrancyGuard 不同，这个实现更简洁，节省了更多的 gas。

### 3.4 UniswapV2Router02 —— 用户的入口

Router 是用户与 Uniswap V2 交互的主要接口，封装了：
- `addLiquidity` / `addLiquidityETH`：添加流动性
- `removeLiquidity` / `removeLiquidityETH`：移除流动性
- `swapExactTokensForTokens` / `swapTokensForExactTokens`：代币交换
- `swapExactETHForTokens` / `swapExactTokensForETH`：ETH 交易

**安全机制**：
- deadline 检查：防止交易长时间 pending 后以不利价格执行
- slippage 控制：通过 amountOutMin / amountInMax 限制滑点
- WETH 转发：自动处理 ETH ↔ WETH 转换

---

## 四、Uniswap V2 的安全设计

### 4.1 K 值验证

每笔交易后必须满足：
```
balance0Adjusted * balance1Adjusted >= reserve0 * reserve1 * 1000^2
```

其中：
```
balanceAdjusted = balance * 1000 - amountIn * 3
```

这确保了交易后扣除手续费的产品不小于交易前。

### 4.2 最小流动性保护

首次添加流动性时，永久锁定 1000 wei 的 LP Token：
```solidity
liquidity = Math.sqrt(amount0.mul(amount1)).sub(MINIMUM_LIQUIDITY);
_mint(address(0), MINIMUM_LIQUIDITY);
```

这防止了第一个 LP 通过极小金额（如 1 wei）来操纵汇率。

### 4.3 ERC20 兼容转账

Uniswap V2 使用底层 `call` 进行代币转账，兼容各种非标准 ERC20 实现（如不返回 bool 的 USDT）：

```solidity
function _safeTransfer(address token, address to, uint value) private {
    (bool success, bytes memory data) = token.call(
        abi.encodeWithSelector(SELECTOR, to, value)
    );
    require(success && (data.length == 0 || abi.decode(data, (bool))));
}
```

---

## 五、本地部署指南

### 5.1 编译合约

```bash
# 安装依赖
forge install

# 编译
forge build
```

### 5.2 启动本地节点并部署

```bash
# 启动 Anvil（新终端）
anvil

# 部署合约
forge script script/DeployUniswapV2.s.sol --rpc-url http://localhost:8545 --broadcast
```

### 5.3 关键：init_code_hash

UniswapV2Library.pairFor() 使用 `init_code_hash` 来计算 Pair 的 CREATE2 地址。**如果你的编译器版本不同，这个 hash 会变化！**

部署脚本会自动输出实际的 init_code_hash，你需要将其更新到 `UniswapV2Library.sol` 中。

### 5.4 运行测试

```bash
forge test -vvv
```

---

## 六、总结：从 Uniswap V2 学到的

1. **简洁即美**——整个核心只有约 300 行代码，却支撑了数十亿美元的交易量
2. **数学至上**——AMM 的本质是数学公式，理解数学才能理解代码
3. **Gas 优化是艺术**——CREATE2、存储槽打包、Assembly 都是精心设计的优化
4. **安全是设计出来的**——K 值验证、重入锁、最小流动性等多层防护
5. **可组合性**——Flash Swap 使得协议可以与其他 DeFi 协议无缝集成

Uniswap V2 是学习 DeFi 的最佳起点。理解了 V2，再去学习 V3 的集中流动性和 V4 的 Hook 架构，就会发现万变不离其宗——它们都是在恒定乘积的基本框架上进行的创新。

---

## 参考链接

- [Uniswap V2 Core](https://github.com/Uniswap/v2-core)
- [Uniswap V2 Periphery](https://github.com/Uniswap/v2-periphery)
- [Uniswap V2 白皮书](https://uniswap.org/whitepaper.pdf)
- [本项目 GitHub 仓库](https://github.com/1952154539/Uniswap-V2-source-code-analysis-and-deployment)
