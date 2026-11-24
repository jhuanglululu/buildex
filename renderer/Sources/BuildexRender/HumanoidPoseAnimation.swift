import Foundation
import simd

// Static poses follow 26.2 HumanoidModel, AnimationUtils and SpearAnimations.
// Server snapshots lack the client's smoothed walk phase; velocity supplies a
// bounded estimate only when the corresponding captured values are absent.
enum HumanoidPoseAnimation {
  struct Part {
    var pivot: SIMD3<Float>
    var angles: SIMD3<Float> = .zero
    var rotation: simd_quatf { EntityModels.rotation(angles) }
  }
  static func poses(_ entity: RenderEntity, seconds: Float = 0) -> [String: Part] {
    let state = entity.animation
    let elapsed = max(0, seconds) * 20
    let age = (state?.age ?? 0) + elapsed
    let velocity = state?.velocity ?? []
    let speed = velocity.count == 3 ? hypot(velocity[0], velocity[2]) : 0
    let walkSpeed = min(1, max(0, state?.walkSpeed ?? speed * 4))
    let walk = (state?.walkPosition ?? (state?.age ?? 0) * walkSpeed) + elapsed * walkSpeed
    let flying = state?.fallFlying ?? (entity.pose == "FALL_FLYING")
    let swim = clamp(state?.swimAmount ?? (entity.pose == "SWIMMING" ? 1 : 0), 0, 1)
    let crouch = state?.crouching ?? (entity.pose == "SNEAKING")
    let using = state?.usingItem == true
    let mainLeft = entity.mainArm == "LEFT"
    let usedLeft = (state?.useHand == "OFF_HAND") != mainLeft
    let attackLeft = state?.attackArm.map { $0 == "LEFT" } ?? mainLeft
    let duration = Float(max(1, state?.swingDuration ?? 6))
    let capturedAttack = state?.attackTime ?? 0
    let progress =
      capturedAttack > 0 || state?.swinging == true
      ? min(1, capturedAttack + elapsed / duration) : 0
    let attack = progress < 1 ? progress : 0
    var parts: [String: Part] = [
      "Head": Part(
        pivot: .zero,
        angles: [entity.pitch * .pi / 180, (entity.yaw - entity.bodyYaw) * .pi / 180, 0]),
      "Body": Part(pivot: .zero), "RightArm": Part(pivot: [-5, 2, 0]),
      "LeftArm": Part(pivot: [5, 2, 0]), "RightLeg": Part(pivot: [-1.9, 12, 0]),
      "LeftLeg": Part(pivot: [1.9, 12, 0]),
    ]
    if flying {
      parts["Head"]!.angles.x = -.pi / 4
    } else if swim > 0 {
      parts["Head"]!.angles.x = angleLerp(parts["Head"]!.angles.x, -.pi / 4, swim)
    }
    var speedValue: Float = 1
    if flying, velocity.count == 3 {
      let squared = velocity.reduce(Float(0)) { $0 + $1 * $1 } / 0.2
      speedValue = max(1, squared * squared * squared)
    }
    parts["RightArm"]!.angles.x = cos(walk * 0.6662 + .pi) * walkSpeed / speedValue
    parts["LeftArm"]!.angles.x = cos(walk * 0.6662) * walkSpeed / speedValue
    parts["RightLeg"]!.angles = [cos(walk * 0.6662) * 1.4 * walkSpeed / speedValue, 0.005, 0.005]
    parts["LeftLeg"]!.angles = [
      cos(walk * 0.6662 + .pi) * 1.4 * walkSpeed / speedValue, -0.005, -0.005,
    ]
    if entity.riding == true {
      parts["RightArm"]!.angles.x -= .pi / 5
      parts["LeftArm"]!.angles.x -= .pi / 5
      parts["RightLeg"]!.angles = [-1.4137167, .pi / 10, 0.07853982]
      parts["LeftLeg"]!.angles = [-1.4137167, -.pi / 10, -0.07853982]
    }
    let unposedRight = parts["RightArm"]!.angles.x
    let unposedLeft = parts["LeftArm"]!.angles.x
    func item(_ left: Bool) -> String? { entity.equipment[left != mainLeft ? "OFF_HAND" : "HAND"] }
    for left in [false, true] {
      let arm = left ? "LeftArm" : "RightArm"
      if let item = item(left), item != "minecraft:air" {
        parts[arm]!.angles.x = parts[arm]!.angles.x * 0.5 - .pi / 10
      }
    }
    let usedArm = usedLeft ? "LeftArm" : "RightArm"
    let otherArm = usedLeft ? "RightArm" : "LeftArm"
    let sign: Float = usedLeft ? -1 : 1
    let head = parts["Head"]!.angles
    let use = using ? state?.useAnimation?.uppercased() ?? "" : ""
    let affectsOtherArm = using && ["BOW", "TRIDENT", "CROSSBOW", "SPEAR"].contains(use)
    if affectsOtherArm {
      // HumanoidModel poses the used arm first and skips the other arm's
      // ITEM pose when this action controls it (including thrown tridents).
      parts[otherArm]!.angles = [usedLeft ? unposedRight : unposedLeft, 0, 0]
    }
    if ["BLOCK", "TRIDENT", "BRUSH"].contains(use) {
      parts[usedArm]!.angles.x = usedLeft ? unposedLeft : unposedRight
    }
    switch use {
    case "BLOCK":
      parts[usedArm]!.angles.x =
        parts[usedArm]!.angles.x * 0.5 - 0.9424779 + clamp(head.x, -.pi * 4 / 9, 0.43633232)
      parts[usedArm]!.angles.y = -sign * .pi / 6 + clamp(head.y, -.pi / 6, .pi / 6)
    case "BOW":
      parts["RightArm"]!.angles.x = -.pi / 2 + head.x
      parts["LeftArm"]!.angles.x = -.pi / 2 + head.x
      parts["RightArm"]!.angles.y = -0.1 + head.y - (usedLeft ? 0.4 : 0)
      parts["LeftArm"]!.angles.y = 0.1 + head.y + (usedLeft ? 0 : 0.4)
    case "TRIDENT": parts[usedArm]!.angles = [parts[usedArm]!.angles.x * 0.5 - .pi, 0, 0]
    case "CROSSBOW":
      let charge = clamp(
        ((state?.useTicks ?? 0) + elapsed) / max(1, state?.crossbowChargeDuration ?? 25), 0, 1)
      parts[usedArm]!.angles = [-0.97079635, -sign * 0.8, 0]
      parts[otherArm]!.angles = [
        lerp(-0.97079635, -.pi / 2, charge), sign * lerp(0.4, 0.85, charge), 0,
      ]
    case "SPYGLASS":
      parts[usedArm]!.angles = [
        clamp(head.x - 1.9198622 - (crouch ? .pi / 12 : 0), -2.4, 3.3), head.y - sign * .pi / 12, 0,
      ]
    case "TOOT_HORN":
      parts[usedArm]!.angles = [clamp(head.x, -1.2, 1.2) - 1.4835298, head.y - sign * .pi / 6, 0]
    case "BRUSH": parts[usedArm]!.angles = [parts[usedArm]!.angles.x * 0.5 - .pi / 5, 0, 0]
    default: break
    }
    for left in [false, true] {
      let arm = left ? "LeftArm" : "RightArm"
      let other = left ? "RightArm" : "LeftArm"
      let slot = left != mainLeft ? "OFF_HAND" : "HAND"
      let sign: Float = left ? -1 : 1
      if !using, state?.swinging != true, item(left) == "minecraft:crossbow",
        entity.equipmentAppearance?[slot]?.chargeType != "none",
        entity.equipmentAppearance?[slot]?.chargeType != nil
      {
        parts[arm]!.angles = [-.pi / 2 + head.x + 0.1, head.y - sign * 0.3, 0]
        parts[other]!.angles = [-1.5 + head.x, head.y + sign * 0.6, 0]
      }
      if item(left)?.hasSuffix("_spear") == true,
        !(affectsOtherArm && left != usedLeft)
      {
        parts[arm]!.angles.x = clamp(
          -.pi / 2 + head.x + 0.8 - (flying || swim > 0 ? 0.9599311 : 0), -.pi * 2 / 3, .pi / 6)
        parts[arm]!.angles.y = clamp(head.y - sign * 0.1, -.pi / 3, .pi / 3)
      }
    }
    if attack > 0 {
      let bodyY = sin(sqrt(attack) * .pi * 2) * (attackLeft ? -0.2 : 0.2)
      parts["Body"]!.angles.y = bodyY
      parts["RightArm"]!.pivot = [-cos(bodyY) * 5, 2, sin(bodyY) * 5]
      parts["LeftArm"]!.pivot = [cos(bodyY) * 5, 2, -sin(bodyY) * 5]
      let arm = attackLeft ? "LeftArm" : "RightArm"
      if state?.swingAnimationType == "STAB" {
        let prepare = -(cos(.pi * clamp(attack / 0.05, 0, 1)) - 1) / 2
        let strike = pow(clamp((attack - 0.05) / 0.15, 0, 1), 2)
        let retract = easeInOutExpo(clamp((attack - 0.4) / 0.6, 0, 1))
        parts[arm]!.angles.x += (90 * prepare - 120 * strike + 30 * retract) * .pi / 180
      } else {
        parts["RightArm"]!.angles.y += bodyY
        parts["LeftArm"]!.angles.y += bodyY
        parts["LeftArm"]!.angles.x += bodyY
        if state?.swingAnimationType != "NONE" {
          let swing = 1 - pow(1 - attack, 4)
          parts[arm]!.angles.x -=
            sin(swing * .pi) * 1.2 + sin(attack * .pi) * -(head.x - 0.7) * 0.75
          parts[arm]!.angles.y += bodyY * 2
          parts[arm]!.angles.z -= sin(attack * .pi) * 0.4
        }
      }
    }
    if crouch {
      parts["Body"]!.angles.x = 0.5
      for arm in ["RightArm", "LeftArm"] {
        parts[arm]!.angles.x += 0.4
        parts[arm]!.pivot.y += 3.2
      }
      parts["Head"]!.pivot.y += 4.2
      parts["Body"]!.pivot.y += 3.2
      parts["RightLeg"]!.pivot.z += 4
      parts["LeftLeg"]!.pivot.z += 4
    }
    for left in [false, true] {
      let arm = left ? "LeftArm" : "RightArm"
      if !(use == "SPYGLASS" && left == usedLeft) {
        let sign: Float = left ? -1 : 1
        parts[arm]!.angles.z += sign * (cos(age * 0.09) * 0.05 + 0.05)
        parts[arm]!.angles.x += sign * sin(age * 0.067) * 0.05
      }
    }
    if swim > 0 {
      let phase = walk.truncatingRemainder(dividingBy: 26)
      if !using {
        for left in [false, true]
        where !(attack > 0 && left == attackLeft) && item(left)?.hasSuffix("_spear") != true {
          let arm = left ? "LeftArm" : "RightArm"
          let sign: Float = left ? 1 : -1
          let x: Float =
            phase < 14
            ? 0 : phase < 22 ? .pi / 2 * (phase - 14) / 8 : .pi / 2 * (1 - (phase - 22) / 4)
          let z: Float =
            phase < 14
            ? .pi + sign * 1.8707964 * (-65 * phase + phase * phase) / -714
            : phase < 22 ? .pi + sign * 1.8707964 * (1 - (phase - 14) / 8) : .pi
          let old = parts[arm]!.angles
          parts[arm]!.angles =
            left
            ? [angleLerp(old.x, x, swim), angleLerp(old.y, .pi, swim), angleLerp(old.z, z, swim)]
            : [lerp(old.x, x, swim), lerp(old.y, .pi, swim), lerp(old.z, z, swim)]
        }
      }
      parts["LeftLeg"]!.angles.x = lerp(parts["LeftLeg"]!.angles.x, 0.3 * cos(walk / 3 + .pi), swim)
      parts["RightLeg"]!.angles.x = lerp(parts["RightLeg"]!.angles.x, 0.3 * cos(walk / 3), swim)
    }
    return parts
  }

  static func motion(_ entity: RenderEntity, part: String) -> ModelMotion? {
    guard let state = entity.animation, let initial = poses(entity)[part] else { return nil }
    let attacking = state.swinging == true || (state.attackTime ?? 0) > 0
    let duration: Float =
      attacking
      ? max(0.05, (1 - (state.attackTime ?? 0)) * Float(state.swingDuration ?? 6) / 20) : 5
    let steps = max(2, min(100, Int(ceil(duration * 20))))
    let frames = (0...steps).map { index -> ModelMotion.Keyframe in
      let time = duration * Float(index) / Float(steps)
      let next = poses(entity, seconds: time)[part]!
      return ModelMotion.Keyframe(
        time: time, rotation: (next.rotation * initial.rotation.inverse).vector,
        translation: next.pivot - initial.pivot)
    }
    // A captured attack completes once. Non-action motion previews five seconds
    // of the captured velocity/use state, then holds instead of inventing events.
    return ModelMotion(
      pivot: initial.pivot, axis: [1, 0, 0], amplitude: 0, period: duration,
      keyframes: frames, repeats: false)
  }

  private static func clamp(_ x: Float, _ low: Float, _ high: Float) -> Float {
    min(high, max(low, x))
  }
  private static func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
  private static func angleLerp(_ a: Float, _ b: Float, _ t: Float) -> Float {
    var delta = (b - a).truncatingRemainder(dividingBy: 2 * .pi)
    if delta < -.pi { delta += 2 * .pi }
    if delta >= .pi { delta -= 2 * .pi }
    return a + delta * t
  }
  private static func easeInOutExpo(_ x: Float) -> Float {
    if x == 0 || x == 1 { return x }
    return x < 0.5 ? pow(2, 20 * x - 10) / 2 : (2 - pow(2, -20 * x + 10)) / 2
  }
}
