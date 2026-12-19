package ops

import "core:c"
import "core:os"
import "core:path/filepath"
import "core:strings"

foreign import miniz_lib "../../vendor/lib/miniz.lib"

MZ_DEFAULT_COMPRESSION :: c.uint(6)

Mz_Zip_Archive :: struct {
	m_archive_size:               c.uint64_t,
	m_central_directory_file_ofs: c.uint64_t,
	m_total_files:                c.uint32_t,
	m_zip_mode:                   c.int,
	m_zip_type:                   c.int,
	m_last_error:                 c.int,
	m_file_offset_alignment:      c.uint64_t,
	m_pAlloc:                     rawptr,
	m_pFree:                      rawptr,
	m_pRealloc:                   rawptr,
	m_pAlloc_opaque:              rawptr,
	m_pRead:                      rawptr,
	m_pWrite:                     rawptr,
	m_pNeeds_keepalive:           rawptr,
	m_pIO_opaque:                 rawptr,
	m_pState:                     rawptr,
}

@(default_calling_convention = "c")
foreign miniz_lib {
	mz_free                         :: proc(p: rawptr) ---
	mz_zip_reader_init_mem          :: proc(pZip: ^Mz_Zip_Archive, pMem: rawptr, size: c.size_t, flags: c.uint) -> c.int ---
	mz_zip_reader_get_num_files     :: proc(pZip: ^Mz_Zip_Archive) -> c.uint ---
	mz_zip_reader_is_file_a_directory :: proc(pZip: ^Mz_Zip_Archive, file_index: c.uint) -> c.int ---
	mz_zip_reader_get_filename      :: proc(pZip: ^Mz_Zip_Archive, file_index: c.uint, pFilename: [^]u8, filename_buf_size: c.uint) -> c.uint ---
	mz_zip_reader_extract_to_heap   :: proc(pZip: ^Mz_Zip_Archive, file_index: c.uint, pSize: ^c.size_t, flags: c.uint) -> rawptr ---
	mz_zip_reader_end               :: proc(pZip: ^Mz_Zip_Archive) -> c.int ---

	mz_zip_writer_init_heap         :: proc(pZip: ^Mz_Zip_Archive, size_to_reserve_at_beginning: c.size_t, initial_allocation_size: c.size_t) -> c.int ---
	mz_zip_writer_add_mem           :: proc(pZip: ^Mz_Zip_Archive, pArchive_name: cstring, pBuf: rawptr, buf_size: c.size_t, level_and_flags: c.uint) -> c.int ---
	mz_zip_writer_finalize_heap_archive :: proc(pZip: ^Mz_Zip_Archive, ppBuf: ^rawptr, pSize: ^c.size_t) -> c.int ---
	mz_zip_writer_end               :: proc(pZip: ^Mz_Zip_Archive) -> c.int ---
}

is_safe_archive_rel_path :: proc(entry: string) -> bool {
	if len(entry) == 0 { return false }
	if entry[0] == '/' || entry[0] == '\\' { return false }
	if strings.contains_rune(entry, ':') || strings.contains_rune(entry, 0) {
		return false
	}
	// Normalize both separators when scanning segments for ".." or "."
	start := 0
	for i := 0; i <= len(entry); i += 1 {
		if i == len(entry) || entry[i] == '/' || entry[i] == '\\' {
			seg := entry[start:i]
			if seg == ".." || seg == "." {
				return false
			}
			start = i + 1
		}
	}
	return true
}

zip_extract_safe :: proc(zip_bytes: []u8, dest_dir: string) -> (extracted: int, ok: bool) {
	if len(zip_bytes) == 0 || len(dest_dir) == 0 { return 0, false }

	zip: Mz_Zip_Archive
	if mz_zip_reader_init_mem(&zip, raw_data(zip_bytes), c.size_t(len(zip_bytes)), 0) == 0 {
		return 0, false
	}
	defer _ = mz_zip_reader_end(&zip)

	_ = os.make_directory_all(dest_dir)
	count := mz_zip_reader_get_num_files(&zip)
	name_buf: [1024]u8

	for i := c.uint(0); i < count; i += 1 {
		nlen := mz_zip_reader_get_filename(&zip, i, &name_buf[0], c.uint(len(name_buf)))
		if nlen == 0 || int(nlen) >= len(name_buf) { return extracted, false }
		// nlen returned by miniz includes trailing NUL when <= buf_size; string(cstring) trims cleanly.
		raw_name := string(cstring(&name_buf[0]))
		trimmed := strings.trim_right(raw_name, "/\\")
		if len(trimmed) == 0 { continue }
		if !is_safe_archive_rel_path(trimmed) {
			return extracted, false
		}

		// Replace '/' with native path separator cleanly via filepath.join.
		parts := strings.split_multi(trimmed, {"/", "\\"}, context.temp_allocator)
		join_args := make([dynamic]string, 0, len(parts) + 1, context.temp_allocator)
		append(&join_args, dest_dir)
		for part in parts {
			if len(part) > 0 { append(&join_args, part) }
		}
		target, jerr := filepath.join(join_args[:], context.temp_allocator)
		if jerr != nil { return extracted, false }

		if mz_zip_reader_is_file_a_directory(&zip, i) != 0 {
			_ = os.make_directory_all(target)
			continue
		}

		parent := filepath.dir(target)
		if len(parent) > 0 { _ = os.make_directory_all(parent) }

		out_sz: c.size_t
		heap_ptr := mz_zip_reader_extract_to_heap(&zip, i, &out_sz, 0)
		if heap_ptr == nil {
			return extracted, false
		}
		data_slice := ([^]u8)(heap_ptr)[:int(out_sz)]
		werr := os.write_entire_file(target, data_slice)
		mz_free(heap_ptr)
		if werr != nil {
			return extracted, false
		}
		extracted += 1
	}

	return extracted, true
}
