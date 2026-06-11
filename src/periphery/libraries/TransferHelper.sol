pragma solidity ^0.8.0;

/**
 * @title TransferHelper
 * @dev 转账辅助库 —— 安全地处理 ERC20 代币和 ETH 的转账
 *
 * 为什么需要这个库？
 * - 部分 ERC20 代币的 transfer/transferFrom 不返回 bool 值（如 USDT、BNB）
 * - 部分 ERC20 代币的 transfer/transferFrom 返回 bool 但不 revert（如早期的 ZRX）
 * - 使用 IERC20 接口直接调用这些代币会 revert（因为 Solidity 检查返回值存在性）
 * - 使用底层 call 并手动验证返回值是最兼容的方式
 *
 * 安全逻辑：
 * 1. 使用底层 call 调用 transfer/transferFrom/approve
 * 2. 成功条件：call 成功 且（返回数据为空 或 解码为 true）
 * 3. 兼容所有 ERC20 变体：标准 ERC20、USDT（不返回）、旧版（返回 false 不 revert）
 */
library TransferHelper {
    function safeApprove(address token, address to, uint value) internal {
        (bool success, bytes memory data) = token.call(abi.encodeWithSelector(0x095ea7b3, to, value));
        require(success && (data.length == 0 || abi.decode(data, (bool))), 'TransferHelper: APPROVE_FAILED');
    }

    function safeTransfer(address token, address to, uint value) internal {
        (bool success, bytes memory data) = token.call(abi.encodeWithSelector(0xa9059cbb, to, value));
        require(success && (data.length == 0 || abi.decode(data, (bool))), 'TransferHelper: TRANSFER_FAILED');
    }

    function safeTransferFrom(address token, address from, address to, uint value) internal {
        (bool success, bytes memory data) = token.call(abi.encodeWithSelector(0x23b872dd, from, to, value));
        require(success && (data.length == 0 || abi.decode(data, (bool))), 'TransferHelper: TRANSFER_FROM_FAILED');
    }

    /**
     * @dev 安全 ETH 转账
     * 使用底层 call 而非 transfer()：
     * - transfer() 只提供 2300 gas，可能导致接收方合约执行失败
     * - call{} 转发所有可用 gas，更灵活安全
     */
    function safeTransferETH(address to, uint value) internal {
        (bool success, ) = to.call{value: value}(new bytes(0));
        require(success, 'TransferHelper: ETH_TRANSFER_FAILED');
    }
}
