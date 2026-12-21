package platform

import "core:slice"
import "core:testing"

@(test)
test_select_included_pids_league_and_riot_client :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tree := make(map[u32]Process_Node)
	defer delete(tree)

	// RiotClientServices.exe (100) is parent of LeagueClientUx.exe (200) and League of Legends.exe (300).
	// Unrelated discord.exe (400), and self P2PShare.exe (500).
	tree[100] = {pid = 100, parent_pid = 1,   exe_lower = "riotclientservices.exe", creation_time = 10}
	tree[200] = {pid = 200, parent_pid = 100, exe_lower = "leagueclientux.exe",     creation_time = 20}
	tree[300] = {pid = 300, parent_pid = 100, exe_lower = "league of legends.exe",  creation_time = 30}
	tree[400] = {pid = 400, parent_pid = 1,   exe_lower = "discord.exe",            creation_time = 40}
	tree[500] = {pid = 500, parent_pid = 1,   exe_lower = "p2pshare.exe",           creation_time = 50}

	// Active League game (primary=300) + extra RiotClientServices.exe -> ancestor 100 subsumes child 300 (no double capture!).
	sel1 := select_included_pids(&tree, 300, {"RiotClientServices.exe"}, 500)
	defer delete(sel1)
	testing.expect_value(t, len(sel1), 1)
	testing.expect_value(t, sel1[0], u32(100))

	// When RiotClientServices is NOT an ancestor of game (sibling trees), both game and RiotClientServices are captured.
	tree[300] = {pid = 300, parent_pid = 1, exe_lower = "league of legends.exe", creation_time = 30}
	sel2 := select_included_pids(&tree, 300, {"riotclientservices.exe"}, 500)
	defer delete(sel2)
	slice.sort(sel2[:])
	testing.expect_value(t, len(sel2), 2)
	testing.expect_value(t, sel2[0], u32(100))
	testing.expect_value(t, sel2[1], u32(300))

	// Standby (primary_pid = 0): extra audio process stays active!
	sel3 := select_included_pids(&tree, 0, {"RiotClientServices.exe"}, 500)
	defer delete(sel3)
	testing.expect_value(t, len(sel3), 1)
	testing.expect_value(t, sel3[0], u32(100))
}

@(test)
test_select_excluded_pids_filters_discord_and_self :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tree := make(map[u32]Process_Node)
	defer delete(tree)

	tree[10] = {pid = 10, parent_pid = 1,  exe_lower = "discord.exe",  creation_time = 10}
	tree[11] = {pid = 11, parent_pid = 10, exe_lower = "helper.exe",   creation_time = 15}
	tree[20] = {pid = 20, parent_pid = 1,  exe_lower = "chrome.exe",   creation_time = 20}
	tree[30] = {pid = 30, parent_pid = 1,  exe_lower = "p2pshare.exe", creation_time = 30}

	sel := select_excluded_pids(&tree, {10, 11, 20, 30}, {"Discord.exe"}, 30)
	defer delete(sel)
	testing.expect_value(t, len(sel), 1)
	testing.expect_value(t, sel[0], u32(20))
}

@(test)
test_select_excluded_pids_dedups_child_processes :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)

	tree := make(map[u32]Process_Node)
	defer delete(tree)

	tree[100] = {pid = 100, parent_pid = 1,   exe_lower = "brave.exe", creation_time = 10}
	tree[101] = {pid = 101, parent_pid = 100, exe_lower = "brave.exe", creation_time = 15}
	tree[200] = {pid = 200, parent_pid = 1,   exe_lower = "discord.exe", creation_time = 20}

	sel := select_excluded_pids(&tree, {100, 101, 200}, {"discord.exe"}, 999)
	defer delete(sel)
	testing.expect_value(t, len(sel), 1)
	testing.expect_value(t, sel[0], u32(100))
}
