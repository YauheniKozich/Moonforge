import simd

extension GothicEnvironment {
    struct StoneVertex {
        var position: SIMD3<Float>
        var normal: SIMD3<Float>
        var tint: SIMD3<Float>
    }

    struct StoneMeshBuilder {
        private let envConfig = MetalConfiguration.Environment.self
        private var mesh: [StoneVertex] = []

        private mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, tint: SIMD3<Float>) {
            let normal = simd_normalize(simd_cross(b - a, c - a))
            mesh.append(contentsOf: [a, b, c, a, c, d].map { StoneVertex(position: $0, normal: normal, tint: tint) })
        }

        private mutating func box(center: SIMD3<Float>, size: SIMD3<Float>, tint: SIMD3<Float>) {
            let lo = center - size * 0.5, hi = center + size * 0.5
            let p: [SIMD3<Float>] = [
                [lo.x, lo.y, lo.z], [hi.x, lo.y, lo.z], [hi.x, hi.y, lo.z], [lo.x, hi.y, lo.z],
                [lo.x, lo.y, hi.z], [hi.x, lo.y, hi.z], [hi.x, hi.y, hi.z], [lo.x, hi.y, hi.z]
            ]
            for face in [[4, 5, 6, 7], [1, 0, 3, 2], [0, 4, 7, 3], [5, 1, 2, 6], [3, 7, 6, 2], [0, 1, 5, 4]] {
                quad(p[face[0]], p[face[1]], p[face[2]], p[face[3]], tint: tint)
            }
        }

        private mutating func ellipsoid(center: SIMD3<Float>, radii: SIMD3<Float>, tint: SIMD3<Float>, openFace: Bool = false) {
            for latitude in 0..<16 {
                for longitude in 0..<32 {
                    func point(_ row: Int, _ column: Int) -> StoneVertex {
                        let theta = Float(row) * .pi / 16
                        let phi = Float(column) * 2 * .pi / 32
                        let direction = SIMD3<Float>(sin(theta) * cos(phi), cos(theta), sin(theta) * sin(phi))
                        return StoneVertex(position: center + direction * radii,
                                           normal: simd_normalize(direction / radii), tint: tint)
                    }
                    let a = point(latitude, longitude), b = point(latitude+1, longitude)
                    let c = point(latitude+1, longitude+1), d = point(latitude, longitude+1)
                    let midpoint = (a.position+b.position+c.position+d.position) * 0.25 - center
                    if openFace, midpoint.z > 0 {
                        let eye = SIMD2<Float>((abs(midpoint.x)-0.062)/0.055, (midpoint.y+0.026)/0.045)
                        if simd_length_squared(eye) < 1 { continue }
                        if abs(midpoint.x) < 0.027, midpoint.y < -0.065 { continue }
                    }
                    mesh.append(contentsOf: [a, b, c, a, c, d])
                }
            }
        }

        private mutating func skullLantern(center: SIMD3<Float>) {
            let firstVertex = mesh.count
            // Negative red marks bone/cavity materials; red > 1 marks emission.
            let bone = SIMD3<Float>(-0.76, 0.71, 0.6)
            let cavity = SIMD3<Float>(-0.006, 0.004, 0.003)
            box(center: center+[0, -0.1, -0.14], size: [0.13, 0.05, 0.24], tint: bone)
            // Human proportions: rounded vault, broad orbital cavities and a narrow mandible.
            ellipsoid(center: center+[0, 0.03, -0.025], radii: [0.13, 0.12, 0.105], tint: bone, openFace: true)
            for side: Float in [-1, 1] {
                let eye = center + SIMD3<Float>(side*0.062, 0.004, 0.062)
                // Recessed dark bowls, raised orbital rims, and small glowing eyes.
                for segment in 0..<24 {
                    let a = Float(segment) * 2 * .pi / 24, b = Float(segment+1) * 2 * .pi / 24
                    func ring(_ angle: Float, inner: Bool) -> SIMD3<Float> {
                        eye + SIMD3<Float>(cos(angle)*(inner ? 0.042 : 0.055),
                                           sin(angle)*(inner ? 0.033 : 0.045), inner ? -0.014 : 0.004)
                    }
                    quad(ring(a, inner: false), ring(b, inner: false), ring(b, inner: true), ring(a, inner: true), tint: bone)
                    quad(ring(a, inner: true), ring(b, inner: true), eye+[0, 0, -0.035], eye+[0, 0, -0.035], tint: cavity)
                }
                ellipsoid(center: eye+[0, 0, -0.026], radii: [0.027, 0.018, 0.004], tint: [1.5, 0.32, 0.045])
                ellipsoid(center: center+[side*0.062, 0.047, 0.045], radii: [0.054, 0.012, 0.027], tint: bone)
                ellipsoid(center: center+[side*0.107, -0.048, 0.024], radii: [0.034, 0.025, 0.044], tint: bone)
                ellipsoid(center: center+[side*0.077, -0.127, 0], radii: [0.018, 0.063, 0.027], tint: bone)
            }
            ellipsoid(center: center+[0, -0.077, 0.039], radii: [0.083, 0.026, 0.041], tint: bone)
            ellipsoid(center: center+[0, 0.006, 0.05], radii: [0.014, 0.035, 0.021], tint: bone)
            quad(
                center+[-0.024, -0.059, 0.087],
                center+[0.024, -0.059, 0.087],
                center+[0, -0.018, 0.087],
                center+[-0.024, -0.059, 0.087],
                tint: cavity
            )
            ellipsoid(center: center+[0, -0.181, 0.025], radii: [0.081, 0.019, 0.044], tint: bone)
            box(center: center+[0, -0.11, 0.065], size: [0.145, 0.027, 0.017], tint: cavity)
            for tooth in 0..<6 {
                let x = (Float(tooth)-2.5)*0.024
                box(center: center+[x, -0.094, 0.078], size: [0.019, 0.027, 0.022], tint: bone)
                box(center: center+[x, -0.135, 0.077], size: [0.018, 0.023, 0.021], tint: bone)
            }
            // Small wall-mounted lanterns rather than oversized decorative heads.
            for index in firstVertex..<mesh.count {
                mesh[index].position = center + (mesh[index].position - center) * envConfig.lanternScale
            }
        }

        mutating func build() -> [StoneVertex] {
            let stone = envConfig.stoneTint
            let floorExtent = envConfig.floorHalfExtent
            let floorY = envConfig.floorY
            quad(
                [-floorExtent, floorY, floorExtent],
                [floorExtent, floorY, floorExtent],
                [floorExtent, floorY, -floorExtent],
                [-floorExtent, floorY, -floorExtent],
                tint: stone
            )
            // Two concentric steps form a genuine raised stone pedestal.
            for (radius, bottom, top) in [
                (envConfig.pedestalOuterRadius, envConfig.pedestalOuterBottomY, envConfig.pedestalOuterTopY),
                (envConfig.pedestalInnerRadius, envConfig.pedestalInnerBottomY, envConfig.pedestalInnerTopY)
            ] {
                for i in 0..<envConfig.pedestalSegments {
                    let a = Float(i) * 2 * .pi / Float(envConfig.pedestalSegments)
                    let b = Float(i + 1) * 2 * .pi / Float(envConfig.pedestalSegments)
                    let p = SIMD3<Float>(sin(a) * radius, top, cos(a) * radius)
                    let q = SIMD3<Float>(sin(b) * radius, top, cos(b) * radius)
                    quad([0, top, 0], p, q, [0, top, 0], tint: stone * 1.25)
                    quad(p, [p.x, bottom, p.z], [q.x, bottom, q.z], q, tint: stone)
                }
            }
            for centerX in envConfig.archPairCentersX {
                let z = envConfig.archZ
                for side: Float in [-1, 1] {
                    let x = centerX + side * envConfig.archPillarHalfOffset
                    for row in 0..<8 {
                        box(center: [x, -1.05 + Float(row) * 0.21, z], size: [0.28, 0.205, 0.4], tint: stone)
                    }
                    box(center: [x, -1.09, z], size: [0.43, 0.22, 0.56], tint: stone)
                    box(center: [x, 0.61, z], size: [0.38, 0.13, 0.5], tint: stone)
                    // Pointed arches: extruded masonry wedges along each rising half.
                    for segment in 0..<12 {
                        func point(_ t: Float, outer: Bool, front: Bool) -> SIMD3<Float> {
                            let width: Float = outer ? 0.91 : 0.67
                            return [centerX + side * width * (1 - t),
                                    0.66 + 1.12 * sin(t * .pi / 2) + (outer ? 0.17 : 0),
                                    z + (front ? 0.2 : -0.2)]
                        }
                        let t = Float(segment) / 12, u = Float(segment + 1) / 12 - 0.003
                        let a = point(t, outer: false, front: true), b = point(u, outer: false, front: true)
                        let c = point(u, outer: true, front: true), d = point(t, outer: true, front: true)
                        quad(a, b, c, d, tint: stone)
                        let shift = SIMD3<Float>(0, 0, -0.4)
                        quad(d+shift, c+shift, b+shift, a+shift, tint: stone)
                        quad(a, a+shift, b+shift, b, tint: stone)
                        quad(c, c+shift, d+shift, d, tint: stone)
                    }
                    skullLantern(center: [x, MetalConfiguration.Lighting.lanternY, z + envConfig.archLanternZOffset])
                }
            }
            return mesh
        }
    }
}
