// SPDX-FileCopyrightText: 2026 Quoti <info@quoti.org>
// SPDX-License-Identifier: MIT

// Copied from: https://github.com/OpenZeppelin/openzeppelin-contracts/blob/0457042d93d9dfd760dbaa06a4d2f1216fdbe297/contracts/utils/math/Math.sol

// See contracts/COMPILERS.md
// solhint-disable-next-line
pragma solidity >=0.4.24 <0.9.0;

library Math256 {
    /// @dev Returns the largest of two numbers.
    function max(uint256 a, uint256 b) internal pure returns (uint256) {
        return a > b ? a : b;
    }

    /// @dev Returns the smallest of two numbers.
    function min(uint256 a, uint256 b) internal pure returns (uint256) {
        return a < b ? a : b;
    }

    /// @dev Returns the largest of two numbers.
    function max(int256 a, int256 b) internal pure returns (int256) {
        return a > b ? a : b;
    }

    /// @dev Returns the smallest of two numbers.
    function min(int256 a, int256 b) internal pure returns (int256) {
        return a < b ? a : b;
    }

    /// @dev Returns the ceiling of the division of two numbers.
    ///
    /// This differs from standard division with `/` in that it rounds up instead
    /// of rounding down.
    function ceilDiv(uint256 a, uint256 b) internal pure returns (uint256) {
        // (a + b - 1) / b can overflow on addition, so we distribute.
        return a == 0 ? 0 : (a - 1) / b + 1;
    }

    /// @dev Returns absolute difference of two numbers.
    function absDiff(uint256 a, uint256 b) internal pure returns (uint256) {
        return a > b ? a - b : b - a;
    }

    function sqrt(uint256 a) internal pure returns (uint256) {
        if (a <= 1) return a;

        uint256 aa = a;
        uint256 xn = 1;

        if (aa >= (1 << 128)) { aa >>= 128; xn <<= 64; }
        if (aa >= (1 << 64))  { aa >>= 64;  xn <<= 32; }
        if (aa >= (1 << 32))  { aa >>= 32;  xn <<= 16; }
        if (aa >= (1 << 16))  { aa >>= 16;  xn <<= 8; }
        if (aa >= (1 << 8))   { aa >>= 8;   xn <<= 4; }
        if (aa >= (1 << 4))   { aa >>= 4;   xn <<= 2; }
        if (aa >= (1 << 2))   { xn <<= 1; }

        xn = (3 * xn) >> 1;

        xn = (xn + a / xn) >> 1;
        xn = (xn + a / xn) >> 1;
        xn = (xn + a / xn) >> 1;
        xn = (xn + a / xn) >> 1;
        xn = (xn + a / xn) >> 1;
        xn = (xn + a / xn) >> 1;

        return xn - (xn > a / xn ? 1 : 0);
    }

    // function sqrtBabylon(uint x) internal pure returns (uint y) {
    //     uint z = (x + 1) / 2;
    //     y = x;
    //     while (z < y) {
    //         y = z;
    //         z = (x / z + z) / 2;
    //     }
    // }

    /**
     * @dev Return the log in base 2 of a positive value rounded towards zero.
     * Returns 0 if given 0.
     */
    // function log2(uint256 x) internal pure returns (uint256 r) {
    //     // If value has upper 128 bits set, log2 result is at least 128
    //     r = SafeCast.toUint(x > 0xffffffffffffffffffffffffffffffff) << 7;
    //     // If upper 64 bits of 128-bit half set, add 64 to result
    //     r |= SafeCast.toUint((x >> r) > 0xffffffffffffffff) << 6;
    //     // If upper 32 bits of 64-bit half set, add 32 to result
    //     r |= SafeCast.toUint((x >> r) > 0xffffffff) << 5;
    //     // If upper 16 bits of 32-bit half set, add 16 to result
    //     r |= SafeCast.toUint((x >> r) > 0xffff) << 4;
    //     // If upper 8 bits of 16-bit half set, add 8 to result
    //     r |= SafeCast.toUint((x >> r) > 0xff) << 3;
    //     // If upper 4 bits of 8-bit half set, add 4 to result
    //     r |= SafeCast.toUint((x >> r) > 0xf) << 2;

    //     // Shifts value right by the current result and use it as an index into this lookup table:
    //     //
    //     // | x (4 bits) |  index  | table[index] = MSB position |
    //     // |------------|---------|-----------------------------|
    //     // |    0000    |    0    |        table[0] = 0         |
    //     // |    0001    |    1    |        table[1] = 0         |
    //     // |    0010    |    2    |        table[2] = 1         |
    //     // |    0011    |    3    |        table[3] = 1         |
    //     // |    0100    |    4    |        table[4] = 2         |
    //     // |    0101    |    5    |        table[5] = 2         |
    //     // |    0110    |    6    |        table[6] = 2         |
    //     // |    0111    |    7    |        table[7] = 2         |
    //     // |    1000    |    8    |        table[8] = 3         |
    //     // |    1001    |    9    |        table[9] = 3         |
    //     // |    1010    |   10    |        table[10] = 3        |
    //     // |    1011    |   11    |        table[11] = 3        |
    //     // |    1100    |   12    |        table[12] = 3        |
    //     // |    1101    |   13    |        table[13] = 3        |
    //     // |    1110    |   14    |        table[14] = 3        |
    //     // |    1111    |   15    |        table[15] = 3        |
    //     //
    //     // The lookup table is represented as a 32-byte value with the MSB positions for 0-15 in the first 16 bytes (most significant half).
    //     assembly ("memory-safe") {
    //         r := or(r, byte(shr(r, x), 0x0000010102020202030303030303030300000000000000000000000000000000))
    //     }
    // }

    // /**
    //  * @dev Returns the square root of a number. If the number is not a perfect square, the value is rounded
    //  * towards zero.
    //  *
    //  * Inspired by Henry S. Warren, Jr.'s "Hacker's Delight" (Chapter 11).
    //  */
    // function sqrt(uint256 a) internal pure returns (uint256) {
    //     if (a == 0) {
    //         return 0;
    //     }

    //     // For our first guess, we get the biggest power of 2 which is smaller than the square root of the target.
    //     //
    //     // We know that the "msb" (most significant bit) of our target number `a` is a power of 2 such that we have
    //     // `msb(a) <= a < 2*msb(a)`. This value can be written `msb(a)=2**k` with `k=log2(a)`.
    //     //
    //     // This can be rewritten `2**log2(a) <= a < 2**(log2(a) + 1)`
    //     // → `sqrt(2**k) <= sqrt(a) < sqrt(2**(k+1))`
    //     // → `2**(k/2) <= sqrt(a) < 2**((k+1)/2) <= 2**(k/2 + 1)`
    //     //
    //     // Consequently, `2**(log2(a) / 2)` is a good first approximation of `sqrt(a)` with at least 1 correct bit.
    //     uint256 result = 1 << (log2(a) >> 1);

    //     // At this point `result` is an estimation with one bit of precision. We know the true value is a uint128,
    //     // since it is the square root of a uint256. Newton's method converges quadratically (precision doubles at
    //     // every iteration). We thus need at most 7 iteration to turn our partial result with one bit of precision
    //     // into the expected uint128 result.
    //     unchecked {
    //         result = (result + a / result) >> 1;
    //         result = (result + a / result) >> 1;
    //         result = (result + a / result) >> 1;
    //         result = (result + a / result) >> 1;
    //         result = (result + a / result) >> 1;
    //         result = (result + a / result) >> 1;
    //         result = (result + a / result) >> 1;
    //         return min(result, a / result);
    //     }
    // }


}
