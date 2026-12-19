package platform

import "core:strings"
import "core:testing"
import win "core:sys/windows"
import "../config"

@(test)
test_sources_enumeration_and_process_priority :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	pid := u32(win.GetCurrentProcessId())
	exe, ok := process_executable_name(pid)
	defer delete(exe)
	testing.expect(t, ok, "resolve own executable name")
	testing.expect(t, strings.has_suffix(strings.to_lower(exe, context.temp_allocator), ".exe"), "exe suffix")

	_, zero_ok := process_executable_name(0)
	testing.expect(t, !zero_ok, "pid 0 fails cleanly")

	srcs := enumerate_sources()
	defer destroy_sources(&srcs)
	has_monitor := false
	for s in srcs {
		if s.kind == .Monitor { has_monitor = true }
	}
	testing.expect(t, has_monitor, "at least one monitor enumerated")

	testing.expect(t, apply_process_priority(.Above_Normal), "set Above_Normal ok")
	testing.expect(t, apply_process_priority(.Normal), "restore Normal ok")
}

@(test)
test_share_group_promotion_and_standby :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	cfg := config.default_config(context.temp_allocator)
	lol := &cfg.share_groups[0]

	lobby := Window_Entry{
		source = {id = 100, kind = .Window, title = "League of Legends", width = 1280, height = 720, process_id = 11},
		exe    = "LeagueClientUx.exe",
	}
	game := Window_Entry{
		source = {id = 200, kind = .Window, title = "League of Legends (TM) Client", width = 1920, height = 1080, process_id = 22},
		exe    = "League of Legends.exe",
	}

	state := Active_Group_State{group_index = 0}
	defer active_group_destroy(&state)

	// 1. Starts with lobby window.
	act1, tgt1 := tick_share_group(&state, lol, {lobby})
	testing.expect_value(t, act1, Group_Tick_Action.Switch_Window)
	testing.expect_value(t, tgt1.source.id, u64(100))

	// 2. Game launches while lobby is still alive -> promotes to game (priority 0 < 1).
	act2, tgt2 := tick_share_group(&state, lol, {lobby, game})
	testing.expect_value(t, act2, Group_Tick_Action.Switch_Window)
	testing.expect_value(t, tgt2.source.id, u64(200))

	// 3. Game ends and lobby hasn't reopened yet -> enters Standby cleanly (audio keeps going).
	act3, _ := tick_share_group(&state, lol, {})
	testing.expect_value(t, act3, Group_Tick_Action.Enter_Standby)
	testing.expect(t, state.in_standby, "group entered standby")

	// 4. Lobby reopens -> switches back cleanly without user re-picking.
	act4, tgt4 := tick_share_group(&state, lol, {lobby})
	testing.expect_value(t, act4, Group_Tick_Action.Switch_Window)
	testing.expect_value(t, tgt4.source.id, u64(100))
	testing.expect(t, !state.in_standby, "exited standby on lobby reopen")

	// 5. Spawning placeholder game window (< 64x64) must not pre-empt live lobby until usable.
	tiny_game := Window_Entry{
		source = {id = 201, kind = .Window, title = "League of Legends (TM) Client", width = 32, height = 32, process_id = 23},
		exe    = "League of Legends.exe",
	}
	act5, _ := tick_share_group(&state, lol, {lobby, tiny_game})
	testing.expect_value(t, act5, Group_Tick_Action.Unchanged)
	gi, found := find_group_for_exe(cfg.share_groups[:], "leagueclientux.exe")
	testing.expect(t, found && gi == 0, "LeagueClientUx.exe resolves to League of Legends share group")
}
