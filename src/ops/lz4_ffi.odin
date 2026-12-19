package ops

import "core:c"

foreign import lz4_lib "../../vendor/lib/lz4.lib"

LZ4F_VERSION :: c.uint(100)

@(default_calling_convention = "c")
foreign lz4_lib {
	LZ4F_isError                    :: proc(code: c.size_t) -> c.uint ---
	LZ4F_getErrorName               :: proc(code: c.size_t) -> cstring ---
	LZ4F_compressFrameBound         :: proc(srcSize: c.size_t, preferencesPtr: rawptr) -> c.size_t ---
	LZ4F_compressFrame              :: proc(dstBuffer: rawptr, dstCapacity: c.size_t, srcBuffer: rawptr, srcSize: c.size_t, preferencesPtr: rawptr) -> c.size_t ---
	LZ4F_createDecompressionContext :: proc(dctxPtr: ^rawptr, version: c.uint) -> c.size_t ---
	LZ4F_freeDecompressionContext   :: proc(dctx: rawptr) -> c.size_t ---
	LZ4F_decompress                 :: proc(dctx: rawptr, dstBuffer: rawptr, dstSizePtr: ^c.size_t, srcBuffer: rawptr, srcSizePtr: ^c.size_t, dOptPtr: rawptr) -> c.size_t ---
}

lz4_compress_frame :: proc(src: []u8, allocator := context.allocator) -> ([]u8, bool) {
	bound := int(LZ4F_compressFrameBound(c.size_t(len(src)), nil))
	if bound <= 0 { return nil, false }
	dst := make([]u8, bound, allocator)
	src_ptr: rawptr = len(src) > 0 ? raw_data(src) : nil
	written := LZ4F_compressFrame(raw_data(dst), c.size_t(bound), src_ptr, c.size_t(len(src)), nil)
	if LZ4F_isError(written) != 0 {
		delete(dst, allocator)
		return nil, false
	}
	// Shrink to exact compressed size.
	out := make([]u8, int(written), allocator)
	copy(out, dst[:int(written)])
	delete(dst, allocator)
	return out, true
}

lz4_decompress_frame :: proc(src: []u8, max_output_bytes: int = 128 * 1024 * 1024, allocator := context.allocator) -> ([]u8, bool) {
	if len(src) == 0 || max_output_bytes <= 0 { return nil, false }

	dctx: rawptr
	rc := LZ4F_createDecompressionContext(&dctx, LZ4F_VERSION)
	if LZ4F_isError(rc) != 0 || dctx == nil { return nil, false }
	defer _ = LZ4F_freeDecompressionContext(dctx)

	out := make([dynamic]u8, 0, min(len(src) * 4, 65536), allocator)
	chunk: [65536]u8
	in_pos := 0

	for {
		dst_sz := c.size_t(len(chunk))
		rem_src := len(src) - in_pos
		src_sz := c.size_t(max(rem_src, 0))
		src_ptr: rawptr = src_sz > 0 ? rawptr(&src[in_pos]) : nil
		hint := LZ4F_decompress(dctx, &chunk[0], &dst_sz, src_ptr, &src_sz, nil)
		if LZ4F_isError(hint) != 0 {
			delete(out)
			return nil, false
		}
		if dst_sz > 0 {
			if len(out) + int(dst_sz) > max_output_bytes {
				delete(out)
				return nil, false
			}
			append(&out, ..chunk[:int(dst_sz)])
		}
		in_pos += int(src_sz)
		if hint == 0 {
			return out[:], true
		}
		if in_pos >= len(src) && dst_sz == 0 {
			delete(out)
			return nil, false
		}
	}
}
