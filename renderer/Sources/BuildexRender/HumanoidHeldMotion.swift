import Foundation
import simd

enum HumanoidHeldMotion {
  struct Transform {
    var rotation: simd_quatf
    var translation: SIMD3<Float>
    var scale: Float = 1
    func apply(_ p: SIMD3<Float>) -> SIMD3<Float> { rotation.act(p * (16 * scale)) + translation }
  }
  static func atEye(_ entity: RenderEntity, slot: String) -> Bool {
    entity.equipment[slot] == "minecraft:spyglass" && entity.animation?.usingItem == true
      && (entity.animation?.attackTime ?? 0) < 0.00001
      && (entity.animation?.useHand == "OFF_HAND" ? slot == "OFF_HAND" : slot == "HAND")
  }
  static func transform(_ entity: RenderEntity, slot: String, slim: Bool, seconds: Float = 0)
    -> Transform
  {
    let left = (slot == "OFF_HAND") != (entity.mainArm == "LEFT")
    if atEye(entity, slot: slot) {
      var head = HumanoidPoseAnimation.poses(entity, seconds: seconds)["Head"]!
      head.angles.x = min(.pi / 2, max(-.pi / 6, head.angles.x))
      // PlayerItemInHandLayer uses HEAD display and CustomHeadLayer's transform
      // for a spyglass held at the eye, rather than the arm attachment.
      return Transform(
        rotation: head.rotation * simd_quatf(angle: .pi, axis: [0, 0, 1]),
        translation: head.pivot + head.rotation.act([left ? 1.5625 : -1.5625, -3.375, 0]),
        scale: 0.625)
    }
    var arm = HumanoidPoseAnimation.poses(entity, seconds: seconds)[left ? "LeftArm" : "RightArm"]!
    if slim { arm.pivot.x += left ? -0.5 : 0.5 }
    let hand =
      simd_quatf(angle: -.pi / 2, axis: [1, 0, 0]) * simd_quatf(angle: .pi, axis: [0, 1, 0])
    var extra = simd_quatf(angle: 0, axis: [1, 0, 0])
    var shift = SIMD3<Float>.zero
    let state = entity.animation
    let attackLeft = state?.attackArm.map { $0 == "LEFT" } ?? (entity.mainArm == "LEFT")
    if state?.swingAnimationType == "STAB", left == attackLeft {
      let start = state?.attackTime ?? 0
      let attack =
        (start > 0 || state?.swinging == true)
        ? min(1, start + max(0, seconds) * 20 / Float(max(1, state?.swingDuration ?? 6))) : 0
      let strike = pow(min(1, max(0, (attack - 0.05) / 0.15)), 2)
      let x = min(1, max(0, (attack - 0.4) / 0.6))
      let retract: Float =
        x == 0 || x == 1 ? x : x < 0.5 ? pow(2, 20 * x - 10) / 2 : (2 - pow(2, -20 * x + 10)) / 2
      // SpearAnimations.thirdPersonAttackItem: rotate around the item-space
      // pivot, then translate by the kinetic weapon's captured forward movement.
      extra = simd_quatf(angle: -70 * (strike - retract) * .pi / 180, axis: [1, 0, 0])
      let pivot: SIMD3<Float> = [0, -0.125, 0.125]
      let forward = entity.equipmentAppearance?[slot]?.kineticForwardMovement ?? 0
      shift = pivot + extra.act(SIMD3(0, forward * (strike - retract), 0) - pivot)
    }
    let offset: SIMD3<Float> = [left ? -1 : 1, 2, -10]
    return Transform(
      rotation: arm.rotation * hand * extra,
      translation: arm.pivot + arm.rotation.act(hand.act(offset + shift * 16)))
  }
  static func motion(_ entity: RenderEntity, slot: String, slim: Bool) -> ModelMotion? {
    guard let armMotion = HumanoidPoseAnimation.motion(entity, part: "RightArm"),
      let timing = armMotion.keyframes
    else { return nil }
    let initial = transform(entity, slot: slot, slim: slim)
    let frames = timing.map { frame -> ModelMotion.Keyframe in
      let next = transform(entity, slot: slot, slim: slim, seconds: frame.time)
      return ModelMotion.Keyframe(
        time: frame.time, rotation: (next.rotation * initial.rotation.inverse).vector,
        translation: next.translation - initial.translation)
    }
    return ModelMotion(
      pivot: initial.translation, axis: [1, 0, 0], amplitude: 0, period: armMotion.period,
      keyframes: frames, repeats: false)
  }
}
