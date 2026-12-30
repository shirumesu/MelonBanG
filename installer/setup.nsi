; Bootstrapper for the Flutter installer. It shows no UI of its own: it
; unpacks the installer and the program archive into a temporary directory,
; runs the installer and removes both when it closes.
;
;   setup.exe [/S] [/D=<dir>]   /S installs without a window and reports by
;                               the exit code; /D, which must come last,
;                               sets the install directory
;
;   makensis /DVERSION=<x.y.z[-pre]> /DNUMERIC_VERSION=<x.y.z.0>
;            /DSETUP_DIR=<installer build> /DPAYLOAD=<program zip>
;            /DOUTFILE=<setup exe> setup.nsi
Unicode true

!include FileFunc.nsh
!include LogicLib.nsh
!include WinVer.nsh

SetCompressor lzma
RequestExecutionLevel user
; Always, so that NSIS shows no window of its own; /S is read below.
SilentInstall silent
Name "MelonBanG"
OutFile "${OUTFILE}"
Icon "..\windows\runner\resources\app_icon.ico"

VIProductVersion "${NUMERIC_VERSION}"
VIAddVersionKey "ProductName" "MelonBanG"
VIAddVersionKey "FileDescription" "MelonBanG Setup"
VIAddVersionKey "ProductVersion" "${VERSION}"
VIAddVersionKey "FileVersion" "${VERSION}"
VIAddVersionKey "LegalCopyright" "Copyright (C) 2026 MelonBanG contributors. Licensed under GPL-3.0."

Section
  ${GetParameters} $2
  ClearErrors
  ${GetOptions} $2 "/S" $3
  ${If} ${Errors}
    StrCpy $6 ""
  ${Else}
    StrCpy $6 " /S"
  ${EndIf}

  ; The installer unpacks with tar.exe, which came with Windows 10 1803, and
  ; without it would end before it has a window to say so.
  ${IfNot} ${AtLeastBuild} 17134
    ${If} $6 == ""
      MessageBox MB_OK|MB_ICONEXCLAMATION "MelonBanG 需要 Windows 10 1803（2018 年 4 月更新）或更高版本，请先更新 Windows。"
    ${EndIf}
    SetErrorLevel 1
    Quit
  ${EndIf}

  InitPluginsDir
  SetOutPath "$PLUGINSDIR\setup"
  File /r "${SETUP_DIR}\*"
  SetOutPath "$PLUGINSDIR"
  ; Already compressed; storing it keeps start-up quick.
  SetCompress off
  File "/oname=payload.zip" "${PAYLOAD}"
  SetCompress auto

  StrCpy $1 '--payload "$PLUGINSDIR\payload.zip"$6'
  ; NSIS takes /D off its own copy of the command line and leaves $INSTDIR
  ; empty when the drive is missing, which would install to the default place
  ; as if nothing had been asked for. ${GetOptions} would end the path at a "/"
  ; and miss an argument quoted as a whole, as PowerShell passes one with
  ; spaces.
  System::Call 'kernel32::GetCommandLine() t.r2'
  StrCpy $4 0
  ${Do}
    StrCpy $3 $2 4 $4
    ${If} $3 == ""
    ${OrIf} $3 == ' /D='
    ${OrIf} $3 == '"/D='
      ${ExitDo}
    ${EndIf}
    IntOp $4 $4 + 1
  ${Loop}
  ${If} $3 != ""
    ; The path runs to the next quote, which it cannot contain, or the end.
    IntOp $4 $4 + 4
    StrCpy $5 $2 1 $4
    ${If} $5 == '"'
      IntOp $4 $4 + 1
    ${EndIf}
    StrCpy $3 ""
    ${Do}
      StrCpy $5 $2 1 $4
      ${If} $5 == ""
      ${OrIf} $5 == '"'
        ${ExitDo}
      ${EndIf}
      StrCpy $3 '$3$5'
      IntOp $4 $4 + 1
    ${Loop}
    ${Do}
      StrCpy $5 $3 1 -1
      ${If} $5 != ' '
        ${ExitDo}
      ${EndIf}
      StrCpy $3 $3 -1
    ${Loop}
    ; The "\." keeps a trailing backslash from escaping the quote, and turns
    ; an empty path into one that the installer refuses.
    StrCpy $1 '$1 --location "$3\."'
  ${EndIf}

  ClearErrors
  ExecWait '"$PLUGINSDIR\setup\melonbang_setup.exe" $1' $0
  ${If} ${Errors}
    ; It could not be started, which leaves $0 undefined.
    StrCpy $0 1
  ${EndIf}
  ; Leave the temporary directory so it can be removed.
  SetOutPath "$TEMP"
  SetErrorLevel $0
SectionEnd
