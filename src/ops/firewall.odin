package ops

import "core:encoding/json"
import "core:fmt"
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
    } | ForEach-Object { Get-NetFirewallRule -AssociatedNetFirewallApplicationFilter $_ })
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

	cmd := strings.concatenate({"powershell.exe -NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -Command \"& { ", script, " }\""}, context.temp_allocator)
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
	escaped_exe, _ := strings.replace_all(exe_path, `'`, `''`, context.temp_allocator)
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
	w_verb := win.utf8_to_wstring("runas", context.temp_allocator)
	w_exe := win.utf8_to_wstring(exe_path, context.temp_allocator)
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
	if sei.hProcess != nil {
		wait_rc := win.WaitForSingleObject(sei.hProcess, 45_000)
		exit_code: win.DWORD = 1
		_ = win.GetExitCodeProcess(sei.hProcess, &exit_code)
		win.CloseHandle(sei.hProcess)
		if wait_rc == win.WAIT_TIMEOUT {
			return Firewall_Status{
				checked = true,
				err     = strings.clone("Windows Firewall setup timed out after 45 seconds", allocator),
			}
		}
	}
	return query_firewall_status(exe_path, false, allocator)
}

configure_firewall_cli :: proc() -> bool {
	base, ok := config.exe_dir(context.temp_allocator)
	if !ok { return false }
	exe, _ := filepath.join({base, "P2PShare.exe"}, context.temp_allocator)
	st := query_firewall_status(exe, true, context.temp_allocator)
	return st.configured && len(st.err) == 0
}
