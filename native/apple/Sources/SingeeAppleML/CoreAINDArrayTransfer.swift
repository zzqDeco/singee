// SPDX-License-Identifier: Apache-2.0

#if canImport(CoreAI)
import CoreAI
import Foundation

internal struct CoreAINDArrayTransferError: Error, Sendable {
    let message: String
}

/// Shared contiguous/strided `NDArray` copy helpers for CoreAI inference engines in `SingeeAppleML`.
///
/// Supports rank-2, rank-3, and rank-4 tensors with `Float32` inputs and `Float32`/`Float16`
/// outputs while keeping `~Escapable` `NDArray` borrows strictly scoped inside synchronous calls.
internal enum CoreAINDArrayTransfer {
    static func expectedContiguousStrides(for shape: [Int]) -> [Int] {
        var strides = [Int](repeating: 1, count: shape.count)
        var acc = 1
        for i in stride(from: shape.count - 1, through: 0, by: -1) {
            strides[i] = acc
            acc *= max(1, shape[i])
        }
        return strides
    }

    static func isContiguous(_ strides: Span<Int>, matching contig: [Int]) -> Bool {
        guard strides.count == contig.count else { return false }
        for i in 0..<contig.count {
            if strides[i] != contig[i] { return false }
        }
        return true
    }

    static func copyToFloat32NDArray(
        _ source: [Float],
        expectedShape: [Int],
        into destND: inout NDArray
    ) throws {
        guard destND.shape == expectedShape else {
            throw CoreAINDArrayTransferError(
                message: "Unexpected input tensor shape \(destND.shape), expected \(expectedShape)."
            )
        }
        guard destND.scalarType == .float32 else {
            throw CoreAINDArrayTransferError(message: "Unexpected input tensor scalar type.")
        }
        let total = expectedShape.reduce(1, *)
        guard source.count >= total else {
            throw CoreAINDArrayTransferError(message: "Input tensor buffer is smaller than expected.")
        }
        let contig = expectedContiguousStrides(for: expectedShape)
        let mv = destND.mutableView(as: Float.self)
        try mv.withUnsafeMutablePointer { dst, _, strides in
            guard strides.count == expectedShape.count else {
                throw CoreAINDArrayTransferError(message: "Unexpected input tensor stride rank.")
            }
            try source.withUnsafeBufferPointer { srcB in
                guard let src = srcB.baseAddress else { return }
                if isContiguous(strides, matching: contig) {
                    dst.update(from: src, count: total)
                } else {
                    switch expectedShape.count {
                    case 4:
                        let d0 = expectedShape[0], d1 = expectedShape[1], d2 = expectedShape[2], d3 = expectedShape[3]
                        let s0 = strides[0], s1 = strides[1], s2 = strides[2], s3 = strides[3]
                        var idx = 0
                        for i0 in 0..<d0 {
                            for i1 in 0..<d1 {
                                for i2 in 0..<d2 {
                                    let base = i0 * s0 + i1 * s1 + i2 * s2
                                    for i3 in 0..<d3 {
                                        dst[base + i3 * s3] = src[idx]
                                        idx += 1
                                    }
                                }
                            }
                        }
                    case 3:
                        let d0 = expectedShape[0], d1 = expectedShape[1], d2 = expectedShape[2]
                        let s0 = strides[0], s1 = strides[1], s2 = strides[2]
                        var idx = 0
                        for i0 in 0..<d0 {
                            for i1 in 0..<d1 {
                                let base = i0 * s0 + i1 * s1
                                for i2 in 0..<d2 {
                                    dst[base + i2 * s2] = src[idx]
                                    idx += 1
                                }
                            }
                        }
                    case 2:
                        let d0 = expectedShape[0], d1 = expectedShape[1]
                        let s0 = strides[0], s1 = strides[1]
                        var idx = 0
                        for i0 in 0..<d0 {
                            let base = i0 * s0
                            for i1 in 0..<d1 {
                                dst[base + i1 * s1] = src[idx]
                                idx += 1
                            }
                        }
                    default:
                        throw CoreAINDArrayTransferError(
                            message: "Unsupported non-contiguous input tensor rank \(expectedShape.count)."
                        )
                    }
                }
            }
        }
    }

    static func copyFromNDArray(
        _ outND: NDArray,
        expectedShape: [Int],
        into dest: inout [Float]
    ) throws {
        guard outND.shape == expectedShape else {
            throw CoreAINDArrayTransferError(
                message: "Unexpected output tensor shape \(outND.shape), expected \(expectedShape)."
            )
        }
        let total = expectedShape.reduce(1, *)
        if dest.count != total {
            dest = [Float](repeating: 0.0, count: total)
        }
        let contig = expectedContiguousStrides(for: expectedShape)

        switch outND.scalarType {
        case .float32:
            let view = outND.view(as: Float.self)
            try view.withUnsafePointer { ptr, _, strides in
                guard strides.count == expectedShape.count else {
                    throw CoreAINDArrayTransferError(message: "Unexpected output tensor stride rank.")
                }
                try dest.withUnsafeMutableBufferPointer { dstB in
                    guard let dst = dstB.baseAddress else { return }
                    if isContiguous(strides, matching: contig) {
                        dst.update(from: ptr, count: total)
                    } else {
                        try copyStridedOutput(
                            expectedShape: expectedShape,
                            strides: strides,
                            dst: dst,
                            readElement: { ptr[$0] }
                        )
                    }
                }
            }
        #if arch(arm64)
        case .float16:
            let view = outND.view(as: Float16.self)
            try view.withUnsafePointer { ptr, _, strides in
                guard strides.count == expectedShape.count else {
                    throw CoreAINDArrayTransferError(message: "Unexpected output tensor stride rank.")
                }
                try dest.withUnsafeMutableBufferPointer { dstB in
                    guard let dst = dstB.baseAddress else { return }
                    if isContiguous(strides, matching: contig) {
                        for i in 0..<total {
                            dst[i] = Float(ptr[i])
                        }
                    } else {
                        try copyStridedOutput(
                            expectedShape: expectedShape,
                            strides: strides,
                            dst: dst,
                            readElement: { Float(ptr[$0]) }
                        )
                    }
                }
            }
        #endif
        default:
            throw CoreAINDArrayTransferError(message: "Unsupported output tensor scalar type.")
        }
    }

    private static func copyStridedOutput(
        expectedShape: [Int],
        strides: Span<Int>,
        dst: UnsafeMutablePointer<Float>,
        readElement: (Int) -> Float
    ) throws {
        switch expectedShape.count {
        case 4:
            let d0 = expectedShape[0], d1 = expectedShape[1], d2 = expectedShape[2], d3 = expectedShape[3]
            let s0 = strides[0], s1 = strides[1], s2 = strides[2], s3 = strides[3]
            var idx = 0
            for i0 in 0..<d0 {
                for i1 in 0..<d1 {
                    for i2 in 0..<d2 {
                        let base = i0 * s0 + i1 * s1 + i2 * s2
                        for i3 in 0..<d3 {
                            dst[idx] = readElement(base + i3 * s3)
                            idx += 1
                        }
                    }
                }
            }
        case 3:
            let d0 = expectedShape[0], d1 = expectedShape[1], d2 = expectedShape[2]
            let s0 = strides[0], s1 = strides[1], s2 = strides[2]
            var idx = 0
            for i0 in 0..<d0 {
                for i1 in 0..<d1 {
                    let base = i0 * s0 + i1 * s1
                    for i2 in 0..<d2 {
                        dst[idx] = readElement(base + i2 * s2)
                        idx += 1
                    }
                }
            }
        case 2:
            let d0 = expectedShape[0], d1 = expectedShape[1]
            let s0 = strides[0], s1 = strides[1]
            var idx = 0
            for i0 in 0..<d0 {
                let base = i0 * s0
                for i1 in 0..<d1 {
                    dst[idx] = readElement(base + i1 * s1)
                    idx += 1
                }
            }
        default:
            throw CoreAINDArrayTransferError(
                message: "Unsupported non-contiguous output tensor rank \(expectedShape.count)."
            )
        }
    }
}
#endif
