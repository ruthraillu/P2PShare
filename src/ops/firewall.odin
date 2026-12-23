package ops

import "core:crypto/sha2"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import win "core:sys/windows"
import "../config"

Firewall_Status :: struct {
	checked:             bool,
	configured:          bool,
	app_udp_blocks:      int,
	restricted_profiles: int,
	rule:                string,
	err:                 string,
}

destroy_firewall_status :: proc(st: ^Firewall_Status, allocator := context.allocator) {
	delete(st.rule, allocator)
	delete(st.err, allocator)
	st^ = {}
}

FIREWALL_PS_BODY :: `
param([string]$Program, [bool]$Apply=$false)
$ErrorActionPreference='Stop'
$digest=[Security.Cryptography.SHA256]::Create()
try { $hash=[BitConverter]::ToString($digest.ComputeHash([Text.Encoding]::UTF8.GetBytes($Program.ToLowerInvariant()))).Replace('-','').Substring(0,24) }
finally { $digest.Dispose() }
$name='P2PShare-UDP-v1-'+$hash
function Get-AppRules([string]$Store) {
    @(Get-NetFirewallApplicationFilter -PolicyStore $Store | Where-Object {
        $_.Program -and [Environment]::ExpandEnvironmentVariables([string]$_.Program) -ieq $Program
    } | ForEach-Object { Get-NetFirewallRule -AssociatedNetFirewallApplicationFilter $_ } | Where-Object { $_ })
}
function Test-UdpRule($Rule) {
    $port=Get-NetFirewallPortFilter -AssociatedNetFirewallRule $Rule
    [string]$port.Protocol -in @('UDP','17','Any','256')
}
function Test-OurProfiles($Rule) {
    $profiles=[int]$Rule.Profile
    $profiles -eq 0 -or ($profiles -band 7) -ne 0
}
if ($Apply) {
    $existing=Get-NetFirewallRule -PolicyStore PersistentStore -Name $name -ErrorAction SilentlyContinue
    if ($existing) {
        $app=Get-NetFirewallApplicationFilter -AssociatedNetFirewallRule $existing
        if ([Environment]::ExpandEnvironmentVariables([string]$app.Program) -ine $Program -or $existing.Group -ne 'P2PShare') { throw 'Firewall rule name conflict' }
        Remove-NetFirewallRule -InputObject $existing
    }
    $local=@(Get-AppRules 'PersistentStore')
    New-NetFirewallRule -PolicyStore PersistentStore -Name $name -DisplayName 'P2PShare - peer media (UDP)' -Group 'P2PShare' -Description 'Allows encrypted P2PShare media and connectivity checks for this executable on Domain, Private and Public networks.' -Program $Program -Direction Inbound -Action Allow -Enabled True -Profile Any -Protocol UDP -LocalPort Any -RemotePort Any -LocalAddress Any -RemoteAddress Any | Out-Null
    foreach ($rule in $local) {
        if ($rule.Name -ne $name -and [string]$rule.Direction -eq 'Inbound' -and [string]$rule.Action -eq 'Block' -and (Test-UdpRule $rule) -and (Test-OurProfiles $rule)) {
            Remove-NetFirewallRule -InputObject $rule
        }
    }
}
if (-not $Apply) {
    try {
        $active=@(Get-AppRules 'ActiveStore')
        $profileList=@(Get-NetFirewallProfile -PolicyStore ActiveStore)
        if ($active.Count -eq 0) {
            $active=@(Get-AppRules 'PersistentStore')
            $profileList=@(Get-NetFirewallProfile -PolicyStore PersistentStore)
        }
    } catch {
        $active=@(Get-AppRules 'PersistentStore')
        $profileList=@(Get-NetFirewallProfile -PolicyStore PersistentStore)
    }
} else {
    $active=@(Get-AppRules 'ActiveStore')
    $profileList=@(Get-NetFirewallProfile -PolicyStore ActiveStore)
}
$coverage=0
$allows=@($active | Where-Object { [string]$_.Enabled -eq 'True' -and [string]$_.Action -eq 'Allow' -and [string]$_.Direction -eq 'Inbound' })
foreach ($allow in $allows) {
    $port=Get-NetFirewallPortFilter -AssociatedNetFirewallRule $allow
    $address=Get-NetFirewallAddressFilter -AssociatedNetFirewallRule $allow
    $ifaceType=Get-NetFirewallInterfaceTypeFilter -AssociatedNetFirewallRule $allow
    $iface=Get-NetFirewallInterfaceFilter -AssociatedNetFirewallRule $allow
    $profiles=[int]$allow.Profile
    $usable=([string]$port.Protocol -in @('UDP','17','Any','256')) -and [string]$port.LocalPort -eq 'Any' -and [string]$port.RemotePort -eq 'Any' -and [string]$address.LocalAddress -eq 'Any' -and [string]$address.RemoteAddress -eq 'Any' -and [string]$ifaceType.InterfaceType -eq 'Any' -and [string]$iface.InterfaceAlias -eq 'Any'
    if ($usable) { if ($profiles -eq 0) { $coverage=$coverage -bor 7 } else { $coverage=$coverage -bor ($profiles -band 7) } }
}
$configured=($coverage -band 7) -eq 7
$blocks=@($active | Where-Object { [string]$_.Enabled -eq 'True' -and [string]$_.Action -eq 'Block' -and [string]$_.Direction -eq 'Inbound' -and (Test-UdpRule $_) -and (Test-OurProfiles $_) })
$restricted=@($profileList | Where-Object { [string]$_.Name -in @('Domain','Private','Public') -and [string]$_.Enabled -eq 'True' -and ([string]$_.AllowInboundRules -eq 'False' -or [string]$_.AllowLocalFirewallRules -eq 'False') })
[pscustomobject]@{ configured=([bool]$configured -and $blocks.Count -eq 0 -and $restricted.Count -eq 0); app_udp_blocks=$blocks.Count; restricted_profiles=$restricted.Count; rule=$name } | ConvertTo-Json -Compress
`

normalize_firewall_exe_path :: proc(exe_path: string, allocator := context.temp_allocator) -> string {
	p := strings.trim_space(exe_path)
	if strings.has_prefix(p, `\\?\UNC\`) || strings.has_prefix(p, `\\?\unc\`) {
		p = strings.concatenate({`\\`, p[8:]}, context.temp_allocator)
	} else if strings.has_prefix(p, `\\?\`) {
		p = p[4:]
	}
	if abs_p, err := filepath.abs(p, context.temp_allocator); err == nil && len(abs_p) > 0 {
		p = abs_p
	}
	return strings.clone(p, allocator)
}

firewall_rule_name_for_exe :: proc(exe_path: string, allocator := context.allocator) -> string {
	norm := normalize_firewall_exe_path(exe_path, context.temp_allocator)
	low := strings.to_lower(norm, context.temp_allocator)
	ctx: sha2.Context_256
	sha2.init_256(&ctx)
	sha2.update(&ctx, transmute([]u8)low)
	digest: [sha2.DIGEST_SIZE_256]u8
	sha2.final(&ctx, digest[:])
	hex_digits := "0123456789ABCDEF"
	buf: [24]u8
	for i := 0; i < 12; i += 1 {
		b := digest[i]
		buf[i * 2 + 0] = hex_digits[b >> 4]
		buf[i * 2 + 1] = hex_digits[b & 0x0f]
	}
	return strings.concatenate({"P2PShare-UDP-v1-", string(buf[:])}, allocator)
}

is_firewall_access_denied :: proc(err_text: string) -> bool {
	if len(err_text) == 0 { return false }
	low := strings.to_lower(err_text, context.temp_allocator)
	return strings.contains(low, "access is denied") ||
		strings.contains(low, "access denied") ||
		strings.contains(low, "acesso negado") ||
		strings.contains(low, "permissão negada") ||
		strings.contains(low, "permissao negada") ||
		strings.contains(low, "unauthorizedaccess") ||
		strings.contains(low, "permissiondenied") ||
		strings.contains(low, "0x80070005")
}

Firewall_Pref_Json :: struct {
	executable: string `json:"executable"`,
	dismissed:  bool   `json:"dismissed"`,
}

firewall_pref_matches :: proc(saved_exe: string, dismissed: bool, current_exe: string) -> bool {
	if !dismissed || len(saved_exe) == 0 || len(current_exe) == 0 { return false }
	a := normalize_firewall_exe_path(saved_exe, context.temp_allocator)
	b := normalize_firewall_exe_path(current_exe, context.temp_allocator)
	return strings.equal_fold(a, b)
}

load_firewall_dismissed :: proc(data_dir, exe_path: string) -> bool {
	if len(data_dir) == 0 || len(exe_path) == 0 { return false }
	pref_path, _ := filepath.join({data_dir, "firewall-state.json"}, context.temp_allocator)
	raw, err := os.read_entire_file(pref_path, context.temp_allocator)
	if err != nil || len(raw) == 0 || len(raw) > 8192 { return false }
	pref: Firewall_Pref_Json
	if json.unmarshal(raw, &pref, .JSON, context.temp_allocator) != nil { return false }
	if !pref.dismissed { return false }
	a := normalize_firewall_exe_path(pref.executable, context.temp_allocator)
	b := normalize_firewall_exe_path(exe_path, context.temp_allocator)
	return strings.equal_fold(a, b)
}

save_firewall_dismissed :: proc(data_dir, exe_path: string, dismissed: bool) {
	if len(data_dir) == 0 || len(exe_path) == 0 { return }
	_ = os.make_directory_all(data_dir)
	pref_path, _ := filepath.join({data_dir, "firewall-state.json"}, context.temp_allocator)
	pref := Firewall_Pref_Json{
		executable = normalize_firewall_exe_path(exe_path, context.temp_allocator),
		dismissed  = dismissed,
	}
	if data, err := json.marshal(pref, {pretty = true}, context.temp_allocator); err == nil {
		_ = os.write_entire_file(pref_path, data)
	}
}

@(private)
resolve_powershell_exe :: proc(allocator := context.temp_allocator) -> string {
	sys_buf: [512]win.WCHAR
	n := win.GetSystemDirectoryW(&sys_buf[0], u32(len(sys_buf)))
	if n > 0 && n < u32(len(sys_buf)) {
		if sys_dir, err := win.utf16_to_utf8(sys_buf[:n], context.temp_allocator); err == nil && len(sys_dir) > 0 {
			ps, _ := filepath.join({sys_dir, "WindowsPowerShell", "v1.0", "powershell.exe"}, allocator)
			return ps
		}
	}
	return strings.clone("powershell.exe", allocator)
}

@(private)
run_hidden_powershell :: proc(script: string, allocator := context.allocator) -> (stdout_text: string, exit_code: u32, ok: bool) {
	sa := win.SECURITY_ATTRIBUTES{
		nLength        = size_of(win.SECURITY_ATTRIBUTES),
		bInheritHandle = true,
	}
	read_pipe, write_pipe: win.HANDLE
	if !win.CreatePipe(&read_pipe, &write_pipe, &sa, 0) {
		return "", 1, false
	}
	defer win.CloseHandle(read_pipe)
	_ = win.SetHandleInformation(read_pipe, win.HANDLE_FLAG_INHERIT, 0)

	ps_exe := resolve_powershell_exe(context.temp_allocator)
	cmd := strings.concatenate({"\"", ps_exe, "\" -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -Command \"& { ", script, " }\""}, context.temp_allocator)
	wcmd := win.utf8_to_wstring(cmd, context.temp_allocator)

	si := win.STARTUPINFOW{
		cb          = size_of(win.STARTUPINFOW),
		dwFlags     = win.STARTF_USESHOWWINDOW | win.STARTF_USESTDHANDLES,
		wShowWindow = 0, // SW_HIDE
		hStdOutput  = write_pipe,
		hStdError   = write_pipe,
	}
	pi := win.PROCESS_INFORMATION{}
	started := win.CreateProcessW(nil, wcmd, nil, nil, true, win.CREATE_NO_WINDOW, nil, nil, &si, &pi)
	win.CloseHandle(write_pipe)
	if !started {
		return "", 1, false
	}
	defer {
		win.CloseHandle(pi.hThread)
		win.CloseHandle(pi.hProcess)
	}

	out := make([dynamic]u8, context.temp_allocator)
	buf: [1024]u8
	for {
		read_bytes: win.DWORD
		if !win.ReadFile(read_pipe, &buf[0], u32(len(buf)), &read_bytes, nil) || read_bytes == 0 {
			break
		}
		append(&out, ..buf[:int(read_bytes)])
	}
	_ = win.WaitForSingleObject(pi.hProcess, 15_000)
	_ = win.GetExitCodeProcess(pi.hProcess, &exit_code)
	return strings.clone(strings.trim_space(string(out[:])), allocator), exit_code, true
}

query_firewall_status :: proc(exe_path: string, apply: bool = false, allocator := context.allocator) -> Firewall_Status {
	norm_exe := normalize_firewall_exe_path(exe_path, context.temp_allocator)
	escaped_exe, _ := strings.replace_all(norm_exe, `'`, `''`, context.temp_allocator)
	script := strings.concatenate({"$fn = { ", FIREWALL_PS_BODY, " }; & $fn -Program '", escaped_exe, "' -Apply:", apply ? "$true" : "$false"}, context.temp_allocator)
	raw, code, ok := run_hidden_powershell(script, context.temp_allocator)
	if !ok || code != 0 {
		return Firewall_Status{
			checked = true,
			err     = strings.clone(len(raw) > 0 ? raw : "Firewall status check failed", allocator),
		}
	}

	Wire :: struct {
		configured:          bool   `json:"configured"`,
		app_udp_blocks:      int    `json:"app_udp_blocks"`,
		restricted_profiles: int    `json:"restricted_profiles"`,
		rule:                string `json:"rule"`,
	}
	w: Wire
	if json.unmarshal(transmute([]u8)raw, &w, .JSON, context.temp_allocator) != nil {
		return Firewall_Status{
			checked = true,
			err     = strings.clone("Unexpected firewall status output", allocator),
		}
	}
	return Firewall_Status{
		checked             = true,
		configured          = w.configured,
		app_udp_blocks      = w.app_udp_blocks,
		restricted_profiles = w.restricted_profiles,
		rule                = strings.clone(w.rule, allocator),
	}
}

open_file_in_default_app :: proc(path: string) -> bool {
	if len(path) == 0 { return false }
	w_verb := win.utf8_to_wstring("open", context.temp_allocator)
	w_path := win.utf8_to_wstring(path, context.temp_allocator)
	res := win.ShellExecuteW(nil, w_verb, w_path, nil, nil, win.SW_SHOWNORMAL)
	return uintptr(res) > 32
}

launch_firewall_configurator :: proc() -> bool {
	base, ok := config.exe_dir(context.temp_allocator)
	if !ok { return false }
	exe, _ := filepath.join({base, "P2PShare.exe"}, context.temp_allocator)
	w_verb := win.utf8_to_wstring("runas", context.temp_allocator)
	w_exe := win.utf8_to_wstring(exe, context.temp_allocator)
	w_args := win.utf8_to_wstring("--configure-firewall", context.temp_allocator)
	res := win.ShellExecuteW(nil, w_verb, w_exe, w_args, nil, win.SW_HIDE)
	return uintptr(res) > 32
}

apply_and_check_firewall :: proc(exe_path: string, hwnd: win.HWND = nil, allocator := context.allocator) -> Firewall_Status {
	norm_exe := normalize_firewall_exe_path(exe_path, context.temp_allocator)
	w_verb := win.utf8_to_wstring("runas", context.temp_allocator)
	w_exe := win.utf8_to_wstring(norm_exe, context.temp_allocator)
	w_args := win.utf8_to_wstring("--configure-firewall", context.temp_allocator)

	sei := win.SHELLEXECUTEINFOW{
		cbSize       = size_of(win.SHELLEXECUTEINFOW),
		fMask        = win.SEE_MASK_NOCLOSEPROCESS,
		hwnd         = hwnd,
		lpVerb       = w_verb,
		lpFile       = w_exe,
		lpParameters = w_args,
		nShow        = win.SW_HIDE,
	}
	if !win.ShellExecuteExW(&sei) {
		return Firewall_Status{
			checked = true,
			err     = strings.clone("Windows Firewall setup was canceled or failed to start", allocator),
		}
	}
	helper_ok := false
	exit_code: win.DWORD = 1
	if sei.hProcess != nil {
		wait_rc := win.WaitForSingleObject(sei.hProcess, 45_000)
		_ = win.GetExitCodeProcess(sei.hProcess, &exit_code)
		win.CloseHandle(sei.hProcess)
		if wait_rc == win.WAIT_TIMEOUT {
			return Firewall_Status{
				checked = true,
				err     = strings.clone("Windows Firewall setup timed out after 45 seconds", allocator),
			}
		}
		helper_ok = wait_rc == win.WAIT_OBJECT_0 && exit_code == 0
	}
	// A zero exit code from the elevated helper already verified the rule with admin rights.
	// Re-querying ActiveStore from an unelevated process can return empty/denied on some Windows setups.
	if helper_ok {
		return Firewall_Status{
			checked    = true,
			configured = true,
			rule       = firewall_rule_name_for_exe(norm_exe, allocator),
		}
	}
	st := query_firewall_status(norm_exe, false, allocator)
	if !st.configured && len(st.err) == 0 {
		st.err = fmt.aprintf("Windows Firewall setup did not confirm the rule (exit code %d)", exit_code, allocator = allocator)
	}
	return st
}

configure_firewall_cli :: proc() -> bool {
	base, ok := config.exe_dir(context.temp_allocator)
	if !ok { return false }
	exe, _ := filepath.join({base, "P2PShare.exe"}, context.temp_allocator)
	st := query_firewall_status(exe, true, context.temp_allocator)
	return st.configured && len(st.err) == 0
}
