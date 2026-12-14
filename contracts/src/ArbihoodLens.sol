// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {IUniswapV3PoolMin, IERC20Min} from "./interfaces/IUniswapV3.sol";

/// @title Arbihood Lens
/// @notice Read-only: every pool's price, liquidity and both balances in one eth_call, and a
///         time-weighted tick per pool. Holds no state. The site and the Telegram bot read through it,
///         and it also works undeployed through an eth_call state override.
contract ArbihoodLens {
    struct PoolState {
        bool ok;
        uint160 sqrtPriceX96;
        int24 tick;
        uint128 liquidity;
        address token0;
        address token1;
        uint256 balance0;
        uint256 balance1;
    }

    function readPools(address[] calldata pools) external view returns (PoolState[] memory states) {
        uint256 n = pools.length;
        states = new PoolState[](n);
        for (uint256 i; i < n; ++i) {
            states[i] = _read(pools[i]);
        }
    }

    /// @notice Arithmetic-mean tick over `secondsAgo` for each pool. When a pool cannot look that far
    ///         back the window halves down to one minute; below that the spot tick is returned with
    ///         window 0.
    function twaps(address[] calldata pools, uint32 secondsAgo)
        external
        view
        returns (int24[] memory ticks, uint32[] memory windows, bool[] memory ok)
    {
        uint256 n = pools.length;
        ticks = new int24[](n);
        windows = new uint32[](n);
        ok = new bool[](n);
        for (uint256 i; i < n; ++i) {
            (ticks[i], windows[i], ok[i]) = _twap(pools[i], secondsAgo);
        }
    }

    function _read(address pool) internal view returns (PoolState memory s) {
        if (pool.code.length == 0) return s;
        try IUniswapV3PoolMin(pool).slot0() returns (
            uint160 sqrtPriceX96, int24 tick, uint16, uint16, uint16, uint8, bool
        ) {
            s.sqrtPriceX96 = sqrtPriceX96;
            s.tick = tick;
        } catch {
            return s;
        }
        try IUniswapV3PoolMin(pool).liquidity() returns (uint128 l) {
            s.liquidity = l;
        } catch {}
        try IUniswapV3PoolMin(pool).token0() returns (address t0) {
            s.token0 = t0;
        } catch {
            return s;
        }
        try IUniswapV3PoolMin(pool).token1() returns (address t1) {
            s.token1 = t1;
        } catch {
            return s;
        }
        s.balance0 = _balance(s.token0, pool);
        s.balance1 = _balance(s.token1, pool);
        s.ok = s.sqrtPriceX96 != 0;
    }

    function _balance(address token, address account) internal view returns (uint256) {
        try IERC20Min(token).balanceOf(account) returns (uint256 b) {
            return b;
        } catch {
            return 0;
        }
    }

    function _twap(address pool, uint32 secondsAgo) internal view returns (int24 tick, uint32 window, bool ok) {
        if (pool.code.length == 0) return (0, 0, false);
        uint32 w = secondsAgo;
        uint32[] memory ago = new uint32[](2);
        while (w >= 60) {
            ago[0] = w;
            ago[1] = 0;
            try IUniswapV3PoolMin(pool).observe(ago) returns (int56[] memory cumulatives, uint160[] memory) {
                int56 delta = cumulatives[1] - cumulatives[0];
                int56 span = int56(uint56(w));
                int24 t = int24(delta / span);
                if (delta < 0 && (delta % span != 0)) t--; // round toward negative infinity
                return (t, w, true);
            } catch {
                w /= 2;
            }
        }
        try IUniswapV3PoolMin(pool).slot0() returns (uint160, int24 spot, uint16, uint16, uint16, uint8, bool) {
            return (spot, 0, true);
        } catch {
            return (0, 0, false);
        }
    }
}
