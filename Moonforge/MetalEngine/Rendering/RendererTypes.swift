//
//  RendererTypes.swift
//  Moonforge
//
//  Created by Yauheni Kozich on 17.03.26.
//

import Metal

// MARK: - Bridged Shader Buffer Indices

extension BufferIndex {
    static var vertices: Int { Int(BufferIndexVertices.rawValue) }
    static var colors: Int { Int(BufferIndexColors.rawValue) }
    static var uniforms: Int { Int(BufferIndexUniforms.rawValue) }
    static var modelParams: Int { Int(BufferIndexModelParams.rawValue) }
}
