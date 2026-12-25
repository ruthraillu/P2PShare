package config

import "core:fmt"
import "core:strings"

Tr_Key :: enum {
	// Hero & Room
	Hero_Title,
	Hero_Subtitle,
	Join_A_Room,
	Room_Dialog_Subtitle,
	Room_Placeholder,
	Name_Placeholder,
	Server_Placeholder,
	Copy_Invite,
	Invite_Copied,
	// Sidebar
	Users_Count_Fmt,
	You_Tag,
	You_Fallback,
	Sharing_Screen,
	In_Room,
	Room_Section,
	// Room Footer
	All_Screens,
	Stream_Settings,
	Share_Screen,
	Stop_Sharing,
	Mute_All,
	Unmute_All,
	Leave_Room,
	Join_Room,
	Join_Btn,
	Grid_View,
	Focus_View,
	Solo_View,
	Stream_Short,
	Quality_Short,
	Share_Short,
	Stop_Short,
	Leave_Short,
	Unmute_Short,
	Toggle_Rail_Tip,
	Expand_Rail_Tip,
	Collapse_Rail_Tip,
	Reset_Rail_Width_Tip,
	// Stage & Stream Tile
	No_Screens_Shared,
	Watch_Screen,
	Stop_Watching,
	Waiting_Preview,
	Reconnecting_Stream,
	Show_Window,
	Standby_Status,
	Sharing_Local,
	Exit_Fullscreen,
	// Share / Quality Dialog
	Share_Dialog_Title,
	Share_Dialog_Subtitle,
	Applications_Tab,
	Displays_Tab,
	Share_Groups_Tab,
	Find_Window_Placeholder,
	No_Matching_Windows,
	Resolution_Upper,
	Fps_Upper,
	Bitrate_Upper,
	Codec_Upper,
	Encoder_Upper,
	Playback_Buffer_Upper,
	Playback_Buffer_Hint,
	Reset,
	Share_Audio_Label,
	Show_Cursor_Label,
	Exclude_App_Audio_Label,
	Start_Sharing,
	Switch_Screen,
	Save_Settings,
	Share_Tab_Quality,
	Share_Tab_Encoder,
	Share_Tab_Playback,
	Presets_Upper,
	Preset_Custom,
	Preset_Default,
	Preset_Name_Placeholder,
	Preset_New_Tip,
	Preset_Update_Tip,
	Preset_Delete_Tip,
	Preset_Delete_Confirm_Title,
	Preset_Delete_Confirm_Desc_Fmt,
	Delete_Action,
	Encoder_Advanced_Upper,
	Encoder_Reset_Defaults,
	Encoder_Auto_Hint,
	Encoder_Preset_Label,
	Encoder_Rc_Label,
	Encoder_Quality_Label,
	Encoder_Threads_Label,
	Encoder_Spatial_Aq,
	Encoder_Multipass_Label,
	Multipass_Single,
	Multipass_Qres,
	Multipass_Fullres,
	Tip_Nvenc_Preset,
	Tip_Nvenc_Rc,
	Tip_Nvenc_Multipass,
	Tip_Nvenc_Aq,
	Tip_Amf_Quality,
	Tip_Amf_Rc,
	Tip_Amf_Preanalysis,
	Tip_Qsv_Preset,
	Tip_Qsv_Lookahead,
	Tip_Sw_Preset,
	Tip_Sw_Threads,
	Encoder_Preanalysis,
	Encoder_Lookahead,
	Amf_Speed,
	Amf_Balanced,
	Amf_Quality,
	Amf_Rc_Vbr_Latency,
	Amf_Rc_Vbr_Peak,
	Nvenc_P1_Fastest,
	Nvenc_P4_Balanced,
	Nvenc_P7_Best,
	Sw_Ultrafast,
	Sw_Superfast,
	Enc_Veryfast,
	Enc_Faster,
	Enc_Fast,
	Enc_Medium,
	// Settings Modal
	Settings,
	Tab_Profile,
	Tab_Appearance,
	Tab_Share_Groups,
	Tab_System,
	Tab_Diagnostics,
	Network_Upper,
	App_Upper,
	Language_Label,
	Process_Priority_Label,
	Firewall_Label,
	Configure_Short,
	Updates_Label,
	// Profile Settings & Crop & Viewer
	Change_Avatar,
	Display_Name_Upper,
	Language_Upper,
	Process_Priority_Upper,
	Priority_Above_Normal,
	Priority_Normal,
	Firewall_Status_Upper,
	Firewall_Check,
	Firewall_Configure,
	Firewall_Ok,
	Firewall_Missing,
	Firewall_Unknown,
	Check_Updates,
	Updates,
	Update_Available_Title,
	Update_Prompt_Subtitle,
	Update_Current_Label,
	Update_New_Label,
	Update_Size_Label,
	Update_Now,
	Download_Update,
	Install_Restart,
	Later,
	Avatar_Crop_Title,
	Avatar_Path_Label,
	Load_Avatar,
	Back,
	Apply,
	Nickname_Upper,
	Add_Nickname_Placeholder,
	Nickname_Hint,
	Remove_Nickname,
	Nickname_Save_Failed,
	Previous_Names_Upper,
	Show_All_Names_Fmt,
	Show_Fewer_Names,
	No_Previous_Names,
	History_Saved_Locally,
	Viewers_Title,
	No_Viewers,
	Always_On_Top,
	Unpin_Top,
	Detach_Window,
	Fullscreen,
	Hide_Preview,
	Show_Preview,
	Open_Image_Tip,
	// Appearance
	Preset_Themes_Upper,
	Base_Color_Label,
	Accent_Color_Label,
	Contrast_Label,
	Corners_Upper,
	Corner_Round,
	Corner_Slightly,
	Corner_Square,
	Builtin_Presets,
	Builtin_Presets_Hint,
	Theme_Dark,
	Theme_Light,
	Theme_High_Contrast,
	Save_Current_Theme,
	Save_Current_Theme_Hint,
	Theme_Name_Placeholder,
	Save_Theme_Btn,
	Saved_Themes_Fmt,
	No_Saved_Themes,
	Delete_Saved_Theme,
	Theme_Controls_Upper,
	Color_Format_Label,
	Color_Format_Hint,
	Base_Accent_Label,
	Base_Accent_Hint,
	Layout_Density_Label,
	Layout_Density_Hint,
	Compact_Label,
	Semantic_Outline_Label,
	Semantic_Outline_Hint,
	Toml_Io_Label,
	Toml_Io_Hint,
	Import_Toml,
	Save_Toml,
	Copy_Toml,
	Reset_Swatches,
	Palette_Swatches_Upper,
	Grp_Backgrounds,
	Grp_Backgrounds_Hint,
	Grp_Borders,
	Grp_Borders_Hint,
	Grp_Text,
	Grp_Text_Hint,
	Grp_Accent,
	Grp_Accent_Hint,
	Grp_Semantic,
	Auto_Adjust_Group,
	Group_Step_Spread,
	Swatch_Group_Lead,
	Swatch_Custom_Override,
	Swatch_Auto_Derived,
	// Appearance Toasts
	Theme_Save_Failed,
	Theme_Write_Failed,
	Theme_Saved,
	Theme_Delete_Failed,
	Theme_Delete_Err,
	Theme_Dialog_Title,
	Theme_Dialog_Err,
	Theme_Import_Failed,
	Theme_Read_Err,
	Theme_Imported,
	Theme_No_Valid_Keys,
	Theme_Exported,
	Theme_Toml_Write_Err,
	Theme_Copied,
	Theme_Copied_Desc,
	// Share Groups & Audio Exclusions
	New_Group,
	Delete_Group,
	Group_Name_Upper,
	Priority_Procs_Upper,
	Extra_Audio_Upper,
	Extra_Audio_Tooltip,
	Audio_Exclusions_Upper,
	Procs_Placeholder,
	Exclusions_Placeholder,
	Custom_Group_Default,
	Processes_Count_Fmt,
	Add_Label,
	No_Processes,
	// Quality / Codec options
	Res_Native,
	Codec_Avc_Compat,
	Codec_Hevc_Eff,
	Codec_Auto_Hevc,
	// Diagnostics
	Allow_Remote_Diag,
	Logging_Enabled,
	Save_Jsonl,
	Copy_Log_File,
	No_Diag_Runs,
	Diag_Uploaded_Fmt,
	Copied_To_Clipboard,
	Current_Version_Fmt,
	Avatar_Read_Err,
	Avatar_Ppm_Err,
	Avatar_Unsupported_Err,
	// Onboarding & Signaling
	Onboarding_Title,
	Onboarding_Subtitle,
	Signaling_Server_Upper,
	Click_To_Reveal,
	Continue,
	Choose_Image,
	Remove,
	// Firewall Modal
	Firewall_Title,
	Firewall_Prompt_Desc,
	Firewall_Checking_Desc,
	Firewall_Applying_Desc,
	Firewall_Allow_Btn,
	Firewall_Not_Now,
	Firewall_Done,
	// Command Palette
	Cmd_Cat_Stream,
	Cmd_Cat_Room,
	Cmd_Cat_Settings,
	Cmd_Cat_Appearance,
	Cmd_Cat_Theme,
	Cmd_Cat_Saved_Theme,
	Cmd_Enable_Compact,
	Cmd_Disable_Compact,
	Cmd_Enable_Outline,
	Cmd_Disable_Outline,
	Cmd_Theme_Dark_Builtin,
	Cmd_Theme_Light_Builtin,
	Cmd_Theme_Hc_Builtin,
	Cmd_Theme_Fmt,
	Cmd_Active_Tag,
	// Common
	None_Label,
	Room_Label,
	Refresh,
	Cancel,
	Save,
	Close,
}

effective_language :: proc(lang: Language) -> Language {
	if lang == .Pt_Br { return .Pt_Br }
	return .English
}

tr :: proc(lang: Language, key: Tr_Key) -> string {
	pt := effective_language(lang) == .Pt_Br
	switch key {
	case .Hero_Title:              return pt ? "Uma sala para suas telas." : "A room for your screens."
	case .Hero_Subtitle:           return pt ? "Escolha o nome de uma sala para reunir todo mundo." : "Choose a room name to get together."
	case .Join_A_Room:             return pt ? "Entrar em uma sala" : "Join a room"
	case .Room_Dialog_Subtitle:    return pt ? "Digite o nome da sala ou cole um link de convite." : "Enter a room name or paste an invite link."
	case .Room_Placeholder:        return pt ? "Nome da sala ou convite" : "Room name or invite"
	case .Name_Placeholder:        return pt ? "Seu nome" : "Your name"
	case .Server_Placeholder:      return pt ? "URL wss:// de sinalização" : "wss:// signaling URL"
	case .Copy_Invite:             return pt ? "Copiar convite" : "Copy invite"
	case .Invite_Copied:           return pt ? "Convite copiado" : "Invite copied"
	case .Users_Count_Fmt:         return pt ? "USUÁRIOS  /  %d" : "USERS  /  %d"
	case .You_Tag:                 return pt ? " (você)" : " (you)"
	case .You_Fallback:            return pt ? "Você" : "You"
	case .Sharing_Screen:          return pt ? "Compartilhando tela" : "Sharing screen"
	case .In_Room:                 return pt ? "Na sala" : "In room"
	case .Room_Section:            return pt ? "SALA" : "ROOM"
	case .All_Screens:             return pt ? "Todas as telas" : "All screens"
	case .Stream_Settings:         return pt ? "Qualidade" : "Stream settings"
	case .Share_Screen:            return pt ? "Compartilhar tela" : "Share screen"
	case .Stop_Sharing:            return pt ? "Parar transmissão" : "Stop sharing"
	case .Mute_All:                return pt ? "Silenciar todos" : "Mute all"
	case .Unmute_All:              return pt ? "Ativar som" : "Unmute all"
	case .Leave_Room:              return pt ? "Sair da sala" : "Leave room"
	case .Join_Room:               return pt ? "Entrar na sala" : "Join room"
	case .Join_Btn:                return pt ? "Entrar" : "Join"
	case .Grid_View:               return pt ? "Grade" : "Grid"
	case .Focus_View:              return pt ? "Foco" : "Focus"
	case .Solo_View:               return pt ? "Solo" : "Solo"
	case .Stream_Short:            return pt ? "Tela" : "Stream"
	case .Quality_Short:           return pt ? "Qualidade" : "Quality"
	case .Share_Short:             return pt ? "Compartilhar" : "Share"
	case .Stop_Short:              return pt ? "Parar" : "Stop"
	case .Leave_Short:             return pt ? "Sair" : "Leave"
	case .Unmute_Short:            return pt ? "Ativar som" : "Unmute"
	case .Toggle_Rail_Tip:         return pt ? "Alternar barra de usuários" : "Toggle users rail"
	case .Expand_Rail_Tip:         return pt ? "Expandir usuários" : "Expand members"
	case .Collapse_Rail_Tip:       return pt ? "Recolher para ícones" : "Collapse to icons"
	case .Reset_Rail_Width_Tip:    return pt ? "Redefinir largura padrão" : "Reset default width"
	case .No_Screens_Shared:       return pt ? "Nenhuma tela compartilhada ainda. Use Compartilhar tela para começar." : "No screens shared yet. Use Share screen to start."
	case .Watch_Screen:            return pt ? "Assistir tela" : "Watch screen"
	case .Stop_Watching:           return pt ? "Parar de assistir" : "Stop watching"
	case .Waiting_Preview:         return pt ? "Aguardando prévia" : "Waiting for preview"
	case .Reconnecting_Stream:     return pt ? "Reconectando..." : "Reconnecting..."
	case .Show_Window:             return pt ? "Mostrar janela" : "Show window"
	case .Standby_Status:          return pt ? "Em espera — aguardando janela do grupo" : "Standby — waiting for group window"
	case .Sharing_Local:           return pt ? "Transmitindo tela" : "Broadcasting screen"
	case .Exit_Fullscreen:         return pt ? "Sair da tela cheia" : "Exit fullscreen"
	case .Share_Dialog_Title:      return pt ? "Compartilhar sua tela" : "Share your screen"
	case .Share_Dialog_Subtitle:   return pt ? "Escolha uma janela, ajuste a qualidade e deixe todos assistirem." : "Pick a window, set your quality, and let everyone take a look."
	case .Applications_Tab:        return pt ? "Aplicativos" : "Applications"
	case .Displays_Tab:            return pt ? "Telas" : "Displays"
	case .Share_Groups_Tab:        return pt ? "Grupos" : "Share groups"
	case .Find_Window_Placeholder: return pt ? "Buscar janela..." : "Find a window..."
	case .No_Matching_Windows:     return pt ? "Nenhuma janela encontrada" : "No matching windows"
	case .Resolution_Upper:        return pt ? "RESOLUÇÃO" : "RESOLUTION"
	case .Fps_Upper:               return pt ? "TAXA DE QUADROS" : "FRAME RATE"
	case .Bitrate_Upper:           return pt ? "TAXA DE BITS" : "BITRATE"
	case .Codec_Upper:             return "CODEC"
	case .Encoder_Upper:           return pt ? "CODIFICADOR" : "ENCODER"
	case .Playback_Buffer_Upper:   return pt ? "BUFFER DE REPRODUÇÃO" : "PLAYBACK BUFFER"
	case .Playback_Buffer_Hint:    return pt ? "Adiciona atraso para suavizar micro-engasgos." : "Adds receive delay to absorb brief stutters."
	case .Reset:                   return pt ? "Zerar" : "Reset"
	case .Share_Audio_Label:       return pt ? "Compartilhar áudio" : "Share audio"
	case .Show_Cursor_Label:       return pt ? "Mostrar cursor do mouse" : "Show mouse pointer"
	case .Exclude_App_Audio_Label: return pt ? "Excluir áudio de apps" : "Exclude app audio"
	case .Start_Sharing:           return pt ? "Iniciar transmissão" : "Start sharing"
	case .Switch_Screen:           return pt ? "Trocar tela" : "Switch screen"
	case .Save_Settings:           return pt ? "Salvar configurações" : "Save settings"
	case .Share_Tab_Quality:       return pt ? "Qualidade" : "Quality"
	case .Share_Tab_Encoder:       return pt ? "Codificador" : "Encoder"
	case .Share_Tab_Playback:      return pt ? "Reprodução" : "Playback"
	case .Presets_Upper:           return "PRESETS"
	case .Preset_Custom:           return pt ? "Personalizado" : "Custom"
	case .Preset_Default:          return pt ? "Padrão" : "Default"
	case .Preset_Name_Placeholder: return pt ? "Nome do preset..." : "Preset name..."
	case .Preset_New_Tip:          return pt ? "Salvar como novo preset" : "Save as new preset"
	case .Preset_Update_Tip:       return pt ? "Atualizar preset" : "Update preset"
	case .Preset_Delete_Tip:       return pt ? "Excluir preset" : "Delete preset"
	case .Preset_Delete_Confirm_Title:    return pt ? "Excluir preset?" : "Delete preset?"
	case .Preset_Delete_Confirm_Desc_Fmt: return pt ? "Remover \"%s\" permanentemente?" : "Permanently remove \"%s\"?"
	case .Delete_Action:           return pt ? "Excluir" : "Delete"
	case .Encoder_Advanced_Upper:  return pt ? "AJUSTES DO CODIFICADOR" : "ENCODER TUNING"
	case .Encoder_Reset_Defaults:  return pt ? "Restaurar padrões" : "Reset defaults"
	case .Encoder_Auto_Hint:       return pt ? "Seleciona automaticamente o melhor codificador de hardware disponível. Escolha um codificador acima para ajustes avançados." : "Automatically picks the best available hardware encoder. Choose a specific encoder above for advanced tuning."
	case .Encoder_Preset_Label:    return "Preset"
	case .Encoder_Rc_Label:        return pt ? "Controle de taxa" : "Rate control"
	case .Encoder_Quality_Label:   return pt ? "Qualidade" : "Quality"
	case .Encoder_Threads_Label:   return "Threads"
	case .Encoder_Spatial_Aq:      return "Spatial AQ"
	case .Encoder_Multipass_Label: return pt ? "Multipasse" : "Multipass"
	case .Multipass_Single:        return pt ? "Passe único" : "Single pass"
	case .Multipass_Qres:          return pt ? "1/4 res" : "Quarter res"
	case .Multipass_Fullres:       return pt ? "Res. total" : "Full res"
	case .Tip_Nvenc_Preset:        return pt ? "P1 é mais rápido e usa menos GPU; P5–P7 melhora a nitidez com maior carga no NVENC." : "P1 is fastest with lowest GPU load; P5–P7 improves sharpness with higher NVENC load."
	case .Tip_Nvenc_Rc:            return pt ? "CBR mantém bitrate constante (mais estável); VBR economiza banda em telas estáticas e sobe em movimento." : "CBR keeps bitrate constant (steadier); VBR saves bandwidth on static screens and bursts on motion."
	case .Tip_Nvenc_Multipass:     return pt ? "Analisa o quadro antes de codificar. 1/4 res ou Res. total melhora detalhes e movimento com pequeno custo de GPU." : "Pre-analyzes each frame before encoding. Quarter/Full res improves detail and motion at a small GPU cost."
	case .Tip_Nvenc_Aq:            return pt ? "Aloca mais bits para áreas planas, gradientes e texto, reduzindo blocos em cenas escuras." : "Allocates more bits to flat areas, gradients, and text, reducing blocking in dark scenes."
	case .Tip_Amf_Quality:         return pt ? "Velocidade prioriza FPS estável; Qualidade melhora nitidez com maior carga no codificador AMD." : "Speed prioritizes steady FPS; Quality improves sharpness with higher AMD encoder load."
	case .Tip_Amf_Rc:              return pt ? "CBR mantém bitrate fixo; VBR Latência/Pico varia conforme o movimento mantendo baixa latência." : "CBR keeps bitrate fixed; VBR Latency/Peak adapts to motion while keeping latency low."
	case .Tip_Amf_Preanalysis:     return pt ? "Pré-analisa cada quadro para melhorar nitidez e distribuição de bits; aumenta o uso de GPU." : "Pre-analyzes frames to improve sharpness and bit allocation; increases GPU usage."
	case .Tip_Qsv_Preset:          return pt ? "Muito rápido usa menos recursos; Rápido/Médio melhora a qualidade de imagem." : "Veryfast uses fewer resources; Fast/Medium improves image quality."
	case .Tip_Qsv_Lookahead:       return pt ? "Analisa quadros futuros para distribuir melhor os bits; melhora qualidade mas adiciona leve latência." : "Inspects upcoming frames for better bit allocation; improves quality with slight added latency."
	case .Tip_Sw_Preset:           return pt ? "Ultrarrápido reduz o uso de CPU; presets mais lentos melhoram a nitidez mas exigem mais do processador." : "Ultrafast lowers CPU usage; slower presets improve sharpness at higher CPU cost."
	case .Tip_Sw_Threads:          return pt ? "Número de threads de CPU usadas para codificar. Auto ajusta conforme seu processador." : "Number of CPU threads used for encoding. Auto scales to your processor."
	case .Encoder_Preanalysis:     return pt ? "Pré-análise" : "Pre-analysis"
	case .Encoder_Lookahead:       return "Look-ahead"
	case .Amf_Speed:               return pt ? "Velocidade" : "Speed"
	case .Amf_Balanced:            return pt ? "Equilibrado" : "Balanced"
	case .Amf_Quality:             return pt ? "Qualidade" : "Quality"
	case .Amf_Rc_Vbr_Latency:      return pt ? "VBR Latência" : "VBR Latency"
	case .Amf_Rc_Vbr_Peak:         return pt ? "VBR Pico" : "VBR Peak"
	case .Nvenc_P1_Fastest:        return pt ? "P1 (Mais rápido)" : "P1 (Fastest)"
	case .Nvenc_P4_Balanced:       return pt ? "P4 (Equilibrado)" : "P4 (Balanced)"
	case .Nvenc_P7_Best:           return pt ? "P7 (Melhor)" : "P7 (Best)"
	case .Sw_Ultrafast:            return pt ? "Ultrarrápido" : "Ultrafast"
	case .Sw_Superfast:            return pt ? "Super-rápido" : "Superfast"
	case .Enc_Veryfast:            return pt ? "Muito rápido" : "Veryfast"
	case .Enc_Faster:              return pt ? "Mais rápido" : "Faster"
	case .Enc_Fast:                return pt ? "Rápido" : "Fast"
	case .Enc_Medium:              return pt ? "Médio" : "Medium"
	case .Settings:                return pt ? "Configurações" : "Settings"
	case .Tab_Profile:             return pt ? "Perfil" : "Profile"
	case .Tab_Appearance:          return pt ? "Aparência" : "Appearance"
	case .Tab_Share_Groups:        return pt ? "Grupos" : "Share groups"
	case .Tab_System:              return pt ? "Sistema" : "System"
	case .Tab_Diagnostics:         return pt ? "Diagnóstico" : "Diagnostics"
	case .Network_Upper:           return pt ? "REDE" : "NETWORK"
	case .App_Upper:               return pt ? "APLICATIVO" : "APPLICATION"
	case .Language_Label:          return pt ? "Idioma" : "Language"
	case .Process_Priority_Label:  return pt ? "Prioridade do processo" : "Process priority"
	case .Firewall_Label:          return pt ? "Firewall do Windows (UDP)" : "Windows Firewall (UDP)"
	case .Configure_Short:         return pt ? "Configurar" : "Configure"
	case .Updates_Label:           return pt ? "Atualizações" : "Updates"
	case .Change_Avatar:           return pt ? "Trocar avatar" : "Change avatar"
	case .Display_Name_Upper:      return pt ? "NOME DE EXIBIÇÃO" : "DISPLAY NAME"
	case .Language_Upper:          return pt ? "IDIOMA" : "LANGUAGE"
	case .Process_Priority_Upper:  return pt ? "PRIORIDADE DO PROCESSO" : "PROCESS PRIORITY"
	case .Priority_Above_Normal:   return pt ? "Acima do normal (recomendado)" : "Above normal (recommended)"
	case .Priority_Normal:         return "Normal"
	case .Firewall_Status_Upper:   return pt ? "FIREWALL DO WINDOWS (UDP)" : "WINDOWS FIREWALL (UDP)"
	case .Firewall_Check:          return pt ? "Verificar" : "Check"
	case .Firewall_Configure:      return pt ? "Configurar firewall" : "Configure firewall"
	case .Firewall_Ok:             return pt ? "Permitido (Domínio/Privado/Público)" : "Allowed (Domain/Private/Public)"
	case .Firewall_Missing:        return pt ? "Regra UDP ausente ou bloqueada" : "UDP rule missing or blocked"
	case .Firewall_Unknown:        return pt ? "Não verificado" : "Not checked"
	case .Check_Updates:           return pt ? "Verificar atualizações" : "Check for updates"
	case .Updates:                 return pt ? "Atualizações" : "Updates"
	case .Update_Available_Title:  return pt ? "Atualização disponível" : "Update available"
	case .Update_Prompt_Subtitle:  return pt ? "Uma nova versão do P2PShare está pronta para instalar." : "A new version of P2PShare is ready to install."
	case .Update_Current_Label:    return pt ? "Versão atual" : "Current version"
	case .Update_New_Label:        return pt ? "Nova versão" : "New version"
	case .Update_Size_Label:       return pt ? "Tamanho do download" : "Download size"
	case .Update_Now:              return pt ? "Atualizar agora" : "Update now"
	case .Download_Update:         return pt ? "Baixar atualização" : "Download update"
	case .Install_Restart:         return pt ? "Instalar e reiniciar" : "Install & restart"
	case .Later:                   return pt ? "Depois" : "Later"
	case .Avatar_Crop_Title:       return pt ? "Ajustar avatar" : "Adjust avatar"
	case .Avatar_Path_Label:       return pt ? "Arquivo de imagem (.ppm P6)" : "Image file (.ppm P6)"
	case .Load_Avatar:             return pt ? "Carregar" : "Load"
	case .Back:                    return pt ? "Voltar" : "Back"
	case .Apply:                   return pt ? "Aplicar" : "Apply"
	case .Nickname_Upper:          return pt ? "APELIDO" : "NICKNAME"
	case .Add_Nickname_Placeholder:return pt ? "Adicionar apelido" : "Add a nickname"
	case .Nickname_Hint:           return pt ? "Só você vê esse apelido." : "Only you can see this nickname."
	case .Remove_Nickname:         return pt ? "Remover apelido" : "Remove nickname"
	case .Nickname_Save_Failed:    return pt ? "Não foi possível salvar o apelido." : "Could not save nickname."
	case .Previous_Names_Upper:    return pt ? "NOMES ANTERIORES" : "PREVIOUS NAMES"
	case .Show_All_Names_Fmt:      return pt ? "Mostrar todos os %d nomes" : "Show all %d names"
	case .Show_Fewer_Names:        return pt ? "Mostrar menos nomes" : "Show fewer names"
	case .No_Previous_Names:       return pt ? "Nenhum nome anterior registrado." : "No previous names seen yet."
	case .History_Saved_Locally:   return pt ? "Histórico salvo neste dispositivo" : "History saved on this device"
	case .Viewers_Title:           return pt ? "Assistindo" : "Viewers"
	case .No_Viewers:              return pt ? "Ninguém assistindo" : "No viewers"
	case .Always_On_Top:           return pt ? "Fixar no topo" : "Pin on top"
	case .Unpin_Top:               return pt ? "Desafixar" : "Unpin"
	case .Detach_Window:           return pt ? "Destacar janela" : "Detach window"
	case .Fullscreen:              return pt ? "Tela cheia" : "Fullscreen"
	case .Hide_Preview:            return pt ? "Ocultar prévia" : "Hide preview"
	case .Show_Preview:            return pt ? "Mostrar prévia" : "Show preview"
	case .Open_Image_Tip:          return pt ? "Abrir imagem no visualizador padrão" : "Open image in default viewer"
	case .Preset_Themes_Upper:     return pt ? "TEMAS PREDEFINIDOS" : "THEME PRESETS"
	case .Base_Color_Label:        return pt ? "Cor de fundo" : "Background"
	case .Accent_Color_Label:      return pt ? "Cor de destaque" : "Accent"
	case .Contrast_Label:          return pt ? "Contraste" : "Contrast"
	case .Corners_Upper:           return pt ? "CANTOS" : "CORNERS"
	case .Corner_Round:            return pt ? "Arredondado" : "Round"
	case .Corner_Slightly:         return pt ? "Suave" : "Slightly round"
	case .Corner_Square:           return pt ? "Quadrado" : "Square"
	case .Builtin_Presets:         return pt ? "Predefinições" : "Built-in Presets"
	case .Builtin_Presets_Hint:    return pt ? "Restaurar uma paleta OKLCH padrão" : "Reset to a standard OKLCH palette"
	case .Theme_Dark:              return pt ? "Escuro" : "Dark"
	case .Theme_Light:             return pt ? "Claro" : "Light"
	case .Theme_High_Contrast:     return pt ? "Alto contraste" : "High Contrast"
	case .Save_Current_Theme:      return pt ? "Salvar tema atual" : "Save Current Theme"
	case .Save_Current_Theme_Hint: return pt ? "Salva <nome>.toml em themes/ para troca rápida" : "Stores <name>.toml in themes/ for instant switching"
	case .Theme_Name_Placeholder:  return pt ? "Nome do tema" : "Theme Name"
	case .Save_Theme_Btn:          return pt ? "Salvar tema" : "Save Theme"
	case .Saved_Themes_Fmt:        return pt ? "Temas salvos (%d) • %s" : "Saved Themes (%d) • %s"
	case .No_Saved_Themes:         return pt ? "Nenhum tema salvo ainda. Digite um nome e clique em Salvar tema." : "No saved themes yet. Enter a name and click Save Theme."
	case .Delete_Saved_Theme:      return pt ? "Excluir tema salvo" : "Delete saved theme"
	case .Theme_Controls_Upper:    return pt ? "CONTROLES DE TEMA" : "THEME CONTROLS"
	case .Color_Format_Label:      return pt ? "Formato de cor" : "Color Display Format"
	case .Color_Format_Hint:       return pt ? "Define o formato nos seletores e leituras de cor" : "Controls all color pickers & readouts"
	case .Base_Accent_Label:       return pt ? "Fundo / Destaque" : "Base / Accent"
	case .Base_Accent_Hint:        return pt ? "Cor base da tela e cor de destaque dos controles" : "Canvas tint & active control accent"
	case .Layout_Density_Label:    return pt ? "Layout compacto" : "Compact layout"
	case .Layout_Density_Hint:     return pt ? "Linhas mais compactas e menor espaçamento vertical" : "Tighter row height and vertical padding"
	case .Compact_Label:           return pt ? "Compacto" : "Compact"
	case .Semantic_Outline_Label:  return pt ? "Modo contorno semântico" : "Semantic Outline Mode"
	case .Semantic_Outline_Hint:   return pt ? "Fundo neutro em alertas, selos e botões destrutivos" : "Neutral bg for alerts, badges & destructive buttons"
	case .Toml_Io_Label:           return pt ? "Importar / Exportar TOML" : "TOML Import / Export"
	case .Toml_Io_Hint:            return pt ? "Compatível com arquivos .toml do CustomUI Showcase" : "Compatible with CustomUI Showcase .toml files"
	case .Import_Toml:             return pt ? "Importar TOML" : "Import TOML"
	case .Save_Toml:               return pt ? "Salvar TOML" : "Save TOML"
	case .Copy_Toml:               return pt ? "Copiar TOML" : "Copy TOML"
	case .Reset_Swatches:          return pt ? "Redefinir cores" : "Reset Swatches"
	case .Palette_Swatches_Upper:  return pt ? "AMOSTRAS DA PALETA" : "PALETTE SWATCHES"
	case .Grp_Backgrounds:         return pt ? "Fundos" : "Backgrounds"
	case .Grp_Backgrounds_Hint:    return pt ? "Derivar bg_1..bg_input a partir de bg_0" : "Auto-step bg_1..bg_input from bg_0"
	case .Grp_Borders:             return pt ? "Bordas" : "Borders"
	case .Grp_Borders_Hint:        return pt ? "Derivar sutil e foco a partir de border_default" : "Auto-step subtle & hover from border_default"
	case .Grp_Text:                return pt ? "Texto" : "Text"
	case .Grp_Text_Hint:           return pt ? "Derivar secundário e atenuado a partir de text_primary" : "Auto-step secondary & muted from text_primary"
	case .Grp_Accent:              return pt ? "Destaque e controles" : "Accent & Controls"
	case .Grp_Accent_Hint:         return pt ? "Derivar botões, texto e controle deslizante do destaque" : "Auto-derive button, fg & thumb from accent"
	case .Grp_Semantic:            return pt ? "Semânticas" : "Semantic"
	case .Auto_Adjust_Group:       return pt ? "Ajuste automático do grupo" : "Auto-adjust group"
	case .Group_Step_Spread:       return pt ? "Amplitude do gradiente" : "Group Step Spread"
	case .Swatch_Group_Lead:       return pt ? "Cor principal do grupo (auto)" : "Group lead (auto)"
	case .Swatch_Custom_Override:  return pt ? "Personalizada" : "Custom override"
	case .Swatch_Auto_Derived:     return pt ? "Derivada automaticamente" : "Auto-derived"
	case .Theme_Save_Failed:       return pt ? "Falha ao salvar tema" : "Theme Save Failed"
	case .Theme_Write_Failed:      return pt ? "Não foi possível gravar o arquivo de tema" : "Could not write theme file"
	case .Theme_Saved:             return pt ? "Tema salvo" : "Theme Saved"
	case .Theme_Delete_Failed:     return pt ? "Falha ao excluir" : "Delete Failed"
	case .Theme_Delete_Err:        return pt ? "Não foi possível excluir o arquivo de tema" : "Could not delete theme file"
	case .Theme_Dialog_Title:      return pt ? "Diálogo de tema" : "Theme Dialog"
	case .Theme_Dialog_Err:        return pt ? "Não foi possível abrir o seletor de arquivos" : "File dialog failed to open"
	case .Theme_Import_Failed:     return pt ? "Falha ao importar" : "Import Failed"
	case .Theme_Read_Err:          return pt ? "Não foi possível ler o arquivo selecionado" : "Could not read selected file"
	case .Theme_Imported:          return pt ? "Tema importado" : "Theme Imported"
	case .Theme_No_Valid_Keys:     return pt ? "Nenhuma chave [theme] válida encontrada no TOML" : "No valid [theme] keys found in TOML"
	case .Theme_Exported:          return pt ? "Tema exportado" : "Theme Exported"
	case .Theme_Toml_Write_Err:    return pt ? "Não foi possível gravar o arquivo TOML" : "Could not write TOML file"
	case .Theme_Copied:            return pt ? "Tema copiado" : "Theme Copied"
	case .Theme_Copied_Desc:       return pt ? "TOML do tema copiado para a área de transferência" : "Copied theme TOML to clipboard"
	case .New_Group:               return pt ? "Novo grupo" : "New group"
	case .Delete_Group:            return pt ? "Remover" : "Delete"
	case .Group_Name_Upper:        return pt ? "NOME DO GRUPO" : "GROUP NAME"
	case .Priority_Procs_Upper:    return pt ? "PROCESSOS PRIORITÁRIOS (VÍDEO + ÁUDIO)" : "PRIORITY PROCESSES (VIDEO + AUDIO)"
	case .Extra_Audio_Upper:       return pt ? "PROCESSOS EXTRAS DE ÁUDIO" : "EXTRA AUDIO PROCESSES"
	case .Extra_Audio_Tooltip:     return pt ? "Também captura áudio de processos em segundo plano (ex.: RiotClientServices.exe para o chat de voz do LoL)." : "Also captures audio from background processes (e.g. RiotClientServices.exe for LoL voice chat)."
	case .Audio_Exclusions_Upper:  return pt ? "EXCLUIR PROCESSOS DO ÁUDIO" : "EXCLUDED AUDIO PROCESSES"
	case .Procs_Placeholder:       return pt ? "ex.: Game.exe" : "e.g. Game.exe"
	case .Exclusions_Placeholder:  return pt ? "ex.: Discord.exe" : "e.g. Discord.exe"
	case .Custom_Group_Default:    return pt ? "Grupo personalizado" : "Custom Group"
	case .Processes_Count_Fmt:     return pt ? "%d processos" : "%d processes"
	case .Add_Label:               return pt ? "Adicionar" : "Add"
	case .No_Processes:            return pt ? "Nenhum processo" : "No processes"
	case .Res_Native:              return pt ? "Nativa" : "Native"
	case .Codec_Avc_Compat:        return pt ? "AVC · Compatível" : "AVC · Compatible"
	case .Codec_Hevc_Eff:          return pt ? "HEVC · Eficiente" : "HEVC · Efficient"
	case .Codec_Auto_Hevc:         return pt ? "Auto · Preferir HEVC" : "Auto · HEVC preferred"
	case .Allow_Remote_Diag:       return pt ? "Permitir envio remoto de diagnóstico" : "Allow server-requested diagnostic uploads"
	case .Logging_Enabled:         return pt ? "Gravar logs de diagnóstico (JSONL)" : "Record diagnostic logs (JSONL)"
	case .Save_Jsonl:              return pt ? "Salvar JSONL" : "Save JSONL"
	case .Copy_Log_File:           return pt ? "Copiar arquivo" : "Copy Log File"
	case .No_Diag_Runs:            return pt ? "Nenhum log gravado ainda." : "No recorded diagnostic runs yet."
	case .Diag_Uploaded_Fmt:       return pt ? "%d log(s) enviados para diagnóstico remoto" : "Uploaded %d remote diagnostic log(s)"
	case .Copied_To_Clipboard:     return pt ? "Copiado para a área de transferência" : "Copied to clipboard"
	case .Current_Version_Fmt:     return pt ? "Versão atual: v%s" : "Current Version: v%s"
	case .Avatar_Read_Err:         return pt ? "Não foi possível ler a imagem (máx. 16 MB)" : "Could not read image file (max 16 MB)"
	case .Avatar_Ppm_Err:          return pt ? "Cabeçalho PPM inválido" : "Invalid PPM header"
	case .Avatar_Unsupported_Err:  return pt ? "Arquivo de imagem não suportado ou corrompido" : "Unsupported or corrupt image file"
	case .Onboarding_Title:       return pt ? "Configurar perfil" : "Profile setup"
	case .Onboarding_Subtitle:    return pt ? "Defina nome de exibição, avatar e servidor de sinalização." : "Display name, optional avatar, and signaling server."
	case .Signaling_Server_Upper: return pt ? "SERVIDOR DE SINALIZAÇÃO" : "SIGNALING SERVER"
	case .Click_To_Reveal:        return pt ? "Clique para revelar" : "Click to reveal"
	case .Continue:               return pt ? "Continuar" : "Continue"
	case .Choose_Image:           return pt ? "Escolher imagem" : "Choose image"
	case .Remove:                 return pt ? "Remover" : "Remove"
	case .Firewall_Title:         return pt ? "Firewall do Windows" : "Windows Firewall"
	case .Firewall_Prompt_Desc:   return pt ? "Permita conexões UDP recebidas para que amigos enviem vídeo e áudio para este aplicativo. O Windows solicitará permissão de administrador." : "Allow incoming UDP connections so friends can send video and audio to this app. Windows will ask for administrator permission."
	case .Firewall_Checking_Desc: return pt ? "Verificando regras do Firewall do Windows..." : "Checking Windows Firewall rules..."
	case .Firewall_Applying_Desc: return pt ? "Aguardando configuração do Firewall do Windows..." : "Waiting for Windows Firewall setup..."
	case .Firewall_Allow_Btn:     return pt ? "Permitir no firewall" : "Allow through firewall"
	case .Firewall_Not_Now:       return pt ? "Agora não" : "Not now"
	case .Firewall_Done:          return pt ? "Concluir" : "Done"
	case .Cmd_Cat_Stream:         return pt ? "Transmissão" : "Stream"
	case .Cmd_Cat_Room:           return pt ? "Sala" : "Room"
	case .Cmd_Cat_Settings:       return pt ? "Configurações" : "Settings"
	case .Cmd_Cat_Appearance:     return pt ? "Aparência" : "Appearance"
	case .Cmd_Cat_Theme:          return pt ? "Tema" : "Theme"
	case .Cmd_Cat_Saved_Theme:    return pt ? "Tema salvo" : "Saved Theme"
	case .Cmd_Enable_Compact:     return pt ? "Ativar layout compacto" : "Enable Compact Layout"
	case .Cmd_Disable_Compact:    return pt ? "Desativar layout compacto" : "Disable Compact Layout"
	case .Cmd_Enable_Outline:     return pt ? "Ativar modo contorno semântico" : "Enable Semantic Outline Mode"
	case .Cmd_Disable_Outline:    return pt ? "Desativar modo contorno semântico" : "Disable Semantic Outline Mode"
	case .Cmd_Theme_Dark_Builtin: return pt ? "Tema: Escuro (padrão)" : "Theme: Dark (Built-in)"
	case .Cmd_Theme_Light_Builtin:return pt ? "Tema: Claro (padrão)" : "Theme: Light (Built-in)"
	case .Cmd_Theme_Hc_Builtin:   return pt ? "Tema: Alto contraste (padrão)" : "Theme: High Contrast (Built-in)"
	case .Cmd_Theme_Fmt:          return pt ? "Tema: %s" : "Theme: %s"
	case .Cmd_Active_Tag:         return pt ? "Ativo" : "Active"
	case .None_Label:             return pt ? "Nenhum" : "None"
	case .Room_Label:             return pt ? "Sala" : "Room"
	case .Refresh:                 return pt ? "Atualizar" : "Refresh"
	case .Cancel:                  return pt ? "Cancelar" : "Cancel"
	case .Save:                    return pt ? "Salvar" : "Save"
	case .Close:                   return pt ? "Fechar" : "Close"
	}
	return ""
}

tr_session_status :: proc(lang: Language, raw: string) -> string {
	if effective_language(lang) != .Pt_Br || len(raw) == 0 {
		return raw
	}
	switch raw {
	case "Enter a room name to join":
		return "Digite o nome de uma sala para entrar"
	case "Connecting to Cloudflare signaling...":
		return "Conectando ao servidor de sinalização..."
	case "Reconnecting to Cloudflare signaling...":
		return "Reconectando ao servidor de sinalização..."
	case "Room connected • Cloudflare signaling":
		return "Conectado à sala • Sinalização Cloudflare"
	case "Left room":
		return "Você saiu da sala"
	}
	if strings.has_prefix(raw, "Signaling rejected (") {
		return fmt.tprintf("Sinalização recusada (%s", raw[len("Signaling rejected ("):])
	}
	if strings.has_prefix(raw, "Signaling: ") {
		return fmt.tprintf("Sinalização: %s", raw[len("Signaling: "):])
	}
	return raw
}

tr_updater_status :: proc(lang: Language, raw: string) -> string {
	if effective_language(lang) != .Pt_Br || len(raw) == 0 {
		return raw
	}
	switch raw {
	case "Not checked yet":
		return "Ainda não verificado"
	case "Checking for updates...":
		return "Verificando atualizações..."
	case "Extracting update...":
		return "Extraindo atualização..."
	case "Signature verification failed":
		return "Falha na verificação de assinatura"
	case "Update checksum mismatch":
		return "Falha na verificação de integridade da atualização"
	case "ZIP extraction failed":
		return "Falha ao extrair arquivo ZIP"
	}
	if strings.has_prefix(raw, "Update check failed (HTTP ") {
		return fmt.tprintf("Falha ao verificar atualizações (HTTP %s", raw[len("Update check failed (HTTP "):])
	}
	if strings.has_prefix(raw, "Update v") && strings.has_suffix(raw, " available") {
		ver := raw[len("Update v") : len(raw) - len(" available")]
		return fmt.tprintf("Atualização v%s disponível", ver)
	}
	if strings.has_prefix(raw, "Up to date (v") && strings.has_suffix(raw, ")") {
		ver := raw[len("Up to date (v") : len(raw) - 1]
		return fmt.tprintf("Atualizado (v%s)", ver)
	}
	if strings.has_prefix(raw, "Downloading v") && strings.has_suffix(raw, "...") {
		ver := raw[len("Downloading v") : len(raw) - 3]
		return fmt.tprintf("Baixando v%s...", ver)
	}
	if strings.has_prefix(raw, "Update v") && strings.has_suffix(raw, " ready to install") {
		ver := raw[len("Update v") : len(raw) - len(" ready to install")]
		return fmt.tprintf("Atualização v%s pronta para instalar", ver)
	}
	return raw
}
