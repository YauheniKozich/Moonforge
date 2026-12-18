import QuartzCore

struct CameraZoomSmoother {
    private var renderedZoom: (logDistance: Float, time: CFTimeInterval)?
    var isZoomAnimating = false

    mutating func smooth(_ state: CameraState, at time: CFTimeInterval) -> CameraState {
        var camera = state
        guard camera.distance.isFinite, camera.distance > 0 else {
            isZoomAnimating = false
            return camera
        }
        let target = log(camera.distance)
        if let previous = renderedZoom {
            // Exponential easing in log space keeps proportional zoom speed
            // consistent at every distance and independent of the frame rate.
            let elapsed = max(0, time - previous.time)
            let weight = Float(1 - exp(-elapsed / 0.08))
            let distance = previous.logDistance + (target - previous.logDistance) * weight
            let isSettled = abs(target - distance) < 0.0001
            let settled = isSettled ? target : distance
            renderedZoom = (settled, time)
            isZoomAnimating = !isSettled
            camera.distance = exp(settled)
        } else {
            renderedZoom = (target, time)
            isZoomAnimating = false
        }
        return camera
    }
}
