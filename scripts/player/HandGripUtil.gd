extends RefCounted

const BLEND_SHAPE_RIGHT: String = "grip_right"
const BLEND_SHAPE_LEFT: String = "grip_left"


static func ensure_hand_grip_blendshapes(skel: Skeleton3D, body_mesh_inst: MeshInstance3D) -> Dictionary:
	var result := {"right_idx": -1, "left_idx": -1}
	if skel == null or body_mesh_inst == null or body_mesh_inst.mesh == null:
		return result

	var right_existing: int = body_mesh_inst.find_blend_shape_by_name(BLEND_SHAPE_RIGHT)
	var left_existing: int = body_mesh_inst.find_blend_shape_by_name(BLEND_SHAPE_LEFT)
	if right_existing >= 0 or left_existing >= 0:
		result["right_idx"] = right_existing
		result["left_idx"] = left_existing
		return result

	var hr_idx: int = _find_hand_bone(skel, true)
	var hl_idx: int = _find_hand_bone(skel, false)
	if hr_idx < 0 and hl_idx < 0:
		return result

	# Skip legacy FBX models that don't have separable palm/finger geometry in hand local space
	var hr_name: String = skel.get_bone_name(hr_idx) if hr_idx >= 0 else ""
	if hr_name == "hand.r":
		return result

	var src: Mesh = body_mesh_inst.mesh
	if src.get_surface_count() == 0:
		return result

	var hr_g: Transform3D = skel.get_bone_global_rest(hr_idx) if hr_idx >= 0 else Transform3D.IDENTITY
	var hr_inv: Transform3D = hr_g.affine_inverse()
	var hl_g: Transform3D = skel.get_bone_global_rest(hl_idx) if hl_idx >= 0 else Transform3D.IDENTITY
	var hl_inv: Transform3D = hl_g.affine_inverse()

	var dst := ArrayMesh.new()
	dst.blend_shape_mode = Mesh.BLEND_SHAPE_MODE_RELATIVE
	dst.add_blend_shape(BLEND_SHAPE_RIGHT)
	dst.add_blend_shape(BLEND_SHAPE_LEFT)

	var saved_skin: Skin = body_mesh_inst.skin
	var saved_overrides: Array[Material] = []
	for surf_ov: int in range(src.get_surface_count()):
		saved_overrides.append(body_mesh_inst.get_surface_override_material(surf_ov))

	var moved_any: bool = false
	for surf: int in range(src.get_surface_count()):
		var arrays: Array = src.surface_get_arrays(surf)
		if arrays.size() <= Mesh.ARRAY_WEIGHTS:
			continue
		var surf_format: int = src.surface_get_format(surf)
		var compress_flags: int = surf_format & Mesh.ARRAY_FLAG_USE_8_BONE_WEIGHTS
		var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var norms_var: Variant = arrays[Mesh.ARRAY_NORMAL]
		var norms: PackedVector3Array = norms_var if norms_var is PackedVector3Array else PackedVector3Array()
		var tangents_var: Variant = arrays[Mesh.ARRAY_TANGENT]
		var has_tangents: bool = tangents_var is PackedFloat32Array and (tangents_var as PackedFloat32Array).size() == verts.size() * 4
		var bones_var: Variant = arrays[Mesh.ARRAY_BONES]
		var weights_var: Variant = arrays[Mesh.ARRAY_WEIGHTS]
		if not (bones_var is PackedInt32Array) or not (weights_var is PackedFloat32Array):
			dst.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [], {}, compress_flags)
			var mat_raw: Material = src.surface_get_material(surf)
			if mat_raw:
				dst.surface_set_material(dst.get_surface_count() - 1, mat_raw)
			continue

		var bones: PackedInt32Array = bones_var
		var weights: PackedFloat32Array = weights_var
		var stride: int = 4 if bones.size() == verts.size() * 4 else 8
		var verts_r := PackedVector3Array()
		verts_r.resize(verts.size())
		verts_r.fill(Vector3.ZERO)
		var verts_l := PackedVector3Array()
		verts_l.resize(verts.size())
		verts_l.fill(Vector3.ZERO)
		var has_norms: bool = norms.size() == verts.size()
		var norms_r := PackedVector3Array()
		var norms_l := PackedVector3Array()
		if has_norms:
			norms_r.resize(verts.size())
			norms_r.fill(Vector3.ZERO)
			norms_l.resize(verts.size())
			norms_l.fill(Vector3.ZERO)

		for vi: int in range(verts.size()):
			var w_r: float = 0.0
			var w_l: float = 0.0
			for k: int in range(stride):
				var b_idx: int = bones[vi * stride + k]
				var w: float = weights[vi * stride + k]
				if hr_idx >= 0 and b_idx == hr_idx:
					w_r += w
				elif hl_idx >= 0 and b_idx == hl_idx:
					w_l += w
			var v_base: Vector3 = verts[vi]
			var n_base: Vector3 = norms[vi] if has_norms else Vector3.UP
			if w_r > 0.35:
				var def_r: Dictionary = _deform_hand_vertex(v_base, n_base, hr_g, hr_inv, true, w_r)
				if bool(def_r.get("changed", false)):
					verts_r[vi] = (def_r["v"] as Vector3) - v_base
					if has_norms:
						norms_r[vi] = (def_r["n"] as Vector3) - n_base
					moved_any = true
			if w_l > 0.35:
				var def_l: Dictionary = _deform_hand_vertex(v_base, n_base, hl_g, hl_inv, false, w_l)
				if bool(def_l.get("changed", false)):
					verts_l[vi] = (def_l["v"] as Vector3) - v_base
					if has_norms:
						norms_l[vi] = (def_l["n"] as Vector3) - n_base
					moved_any = true

		var bs_r := []
		bs_r.resize(Mesh.ARRAY_MAX)
		bs_r[Mesh.ARRAY_VERTEX] = verts_r
		if has_norms:
			bs_r[Mesh.ARRAY_NORMAL] = norms_r
		if has_tangents:
			var tan_r := PackedFloat32Array()
			tan_r.resize(verts.size() * 4)
			tan_r.fill(0.0)
			bs_r[Mesh.ARRAY_TANGENT] = tan_r

		var bs_l := []
		bs_l.resize(Mesh.ARRAY_MAX)
		bs_l[Mesh.ARRAY_VERTEX] = verts_l
		if has_norms:
			bs_l[Mesh.ARRAY_NORMAL] = norms_l
		if has_tangents:
			var tan_l := PackedFloat32Array()
			tan_l.resize(verts.size() * 4)
			tan_l.fill(0.0)
			bs_l[Mesh.ARRAY_TANGENT] = tan_l

		dst.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays, [bs_r, bs_l], {}, compress_flags)
		var mat: Material = src.surface_get_material(surf)
		if mat:
			dst.surface_set_material(dst.get_surface_count() - 1, mat)

	if not moved_any:
		return result

	body_mesh_inst.mesh = dst
	if saved_skin != null:
		body_mesh_inst.skin = saved_skin
	for surf_ov: int in range(mini(saved_overrides.size(), dst.get_surface_count())):
		if saved_overrides[surf_ov] != null:
			body_mesh_inst.set_surface_override_material(surf_ov, saved_overrides[surf_ov])
	result["right_idx"] = body_mesh_inst.find_blend_shape_by_name(BLEND_SHAPE_RIGHT)
	result["left_idx"] = body_mesh_inst.find_blend_shape_by_name(BLEND_SHAPE_LEFT)
	return result


static func apply_grip_blendshapes(body_mesh_inst: MeshInstance3D, right_idx: int, left_idx: int, right_grip: float, left_grip: float) -> void:
	if body_mesh_inst == null:
		return
	if right_idx >= 0:
		body_mesh_inst.set_blend_shape_value(right_idx, clampf(right_grip, 0.0, 1.0))
	if left_idx >= 0:
		body_mesh_inst.set_blend_shape_value(left_idx, clampf(left_grip, 0.0, 1.0))


static func _find_hand_bone(skel: Skeleton3D, is_right: bool) -> int:
	var candidates: Array = ["Hand.R", "hand.r"] if is_right else ["Hand.L", "hand.l"]
	for cand: String in candidates:
		var idx: int = skel.find_bone(cand)
		if idx >= 0:
			return idx
	return -1


static func _deform_hand_vertex(v: Vector3, n: Vector3, h_g: Transform3D, h_inv: Transform3D, is_right: bool, weight: float) -> Dictionary:
	var vl: Vector3 = h_inv * v
	var nl: Vector3 = (h_inv.basis * n).normalized()
	var w_clamped: float = clampf(weight, 0.0, 1.0)

	# Hand.R: palm faces -X, +Y along fingers, +Z toward thumb. +Z rot curls +Y -> -X.
	# Hand.L: palm faces +X, +Y along fingers, +Z toward thumb. -Z rot curls +Y -> +X.
	const AXIS_Z := Vector3(0.0, 0.0, 1.0)
	var palm_sign: float = -1.0 if is_right else 1.0
	var curl_sign: float = 1.0 if is_right else -1.0

	var thumb_blend: float = smoothstep(0.028, 0.052, vl.z) * smoothstep(0.012, 0.032, vl.y) * (1.0 - smoothstep(0.084, 0.104, vl.y))
	var finger_blend: float = (1.0 - smoothstep(0.034, 0.048, vl.z)) * smoothstep(0.062, 0.082, vl.y)
	if thumb_blend <= 0.0001 and finger_blend <= 0.0001:
		return {"changed": false}

	var vl_out: Vector3 = vl
	var nl_out: Vector3 = nl

	if thumb_blend > 0.0001:
		var t_amt: float = clampf((vl.z - 0.028) / 0.048, 0.0, 1.0) * w_clamped
		var pivot := Vector3(palm_sign * 0.010, 0.036, 0.032)
		var rel: Vector3 = vl - pivot
		var yaw_thumb := Basis(Vector3.UP, palm_sign * deg_to_rad(52.0) * t_amt)
		var roll_thumb := Basis(AXIS_Z, curl_sign * deg_to_rad(22.0) * t_amt)
		var b_thumb: Basis = roll_thumb * yaw_thumb
		var v_thumb: Vector3 = pivot + b_thumb * rel + Vector3(palm_sign * 0.012 * t_amt, 0.008 * t_amt, -0.010 * t_amt)
		var n_thumb: Vector3 = (b_thumb * nl).normalized()
		vl_out += (v_thumb - vl) * thumb_blend
		nl_out = nl_out.lerp(n_thumb, thumb_blend * w_clamped).normalized()

	if finger_blend > 0.0001:
		var knuckle_y: float = 0.068
		var mcp_t: float = smoothstep(0.064, 0.094, vl.y)
		var pip_t: float = smoothstep(0.092, 0.124, vl.y)
		var pinky_stagger: float = clampf((0.035 - vl.z) / 0.070, 0.0, 1.0) * 0.10
		var a1: float = deg_to_rad(58.0) * (1.0 + pinky_stagger) * mcp_t * w_clamped
		var p1 := Vector3(palm_sign * 0.012, knuckle_y, vl.z)
		var b1 := Basis(AXIS_Z, curl_sign * a1)
		var v_finger: Vector3 = p1 + b1 * (vl - p1)
		var n_finger: Vector3 = (b1 * nl).normalized()
		if pip_t > 0.0:
			var a2: float = deg_to_rad(54.0) * (1.0 + pinky_stagger) * pip_t * w_clamped
			var p2: Vector3 = p1 + b1 * Vector3(0.0, 0.026, 0.0)
			var b2 := Basis(AXIS_Z, curl_sign * a2)
			v_finger = p2 + b2 * (v_finger - p2)
			n_finger = (b2 * n_finger).normalized()
		vl_out += (v_finger - vl) * finger_blend
		nl_out = nl_out.lerp(n_finger, finger_blend * w_clamped).normalized()

	return {"changed": true, "v": h_g * vl_out, "n": (h_g.basis * nl_out).normalized()}
