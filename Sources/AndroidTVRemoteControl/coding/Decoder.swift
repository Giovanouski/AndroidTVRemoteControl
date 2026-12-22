
//
//  Decoder.swift
//
//  Created by Roman Odyshew on 16.12.2023.
//

import Foundation

class Decoder {

    static func decodeVarint(
        _ data: Data
    ) -> (value: UInt, bytesCount: Int)? {
        return decodeVarint(Array(data))
    }

    static func decodeVarint(
        _ data: [UInt8]
    ) -> (value: UInt, bytesCount: Int)? {

        var value: UInt = 0

        for (index, byte) in data.prefix(5).enumerated() {

            if index == 4 && byte > 0x0F {
                return nil
            }

            value |= UInt(byte & 0x7F) << (index * 7)

            if byte & 0x80 == 0 {
                return (value, index + 1)
            }
        }

        return nil
    }
}
