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
  InitPluginsDir
  SetOutPath "$PLUGINSDIR\setup"
  File /r "${SETUP_DIR}\*"
  SetOutPath "$PLUGINSDIR"
  ; Already compressed; storing it keeps start-up quick.
  SetCompress off
  File "/oname=payload.zip" "${PAYLOAD}"
  SetCompress auto

  StrCpy $1 '--payload "$PLUGINSDIR\payload.zip"'
  ${GetParameters} $2
  ClearErrors
  ${GetOptions} $2 "/S" $3
  ${IfNot} ${Errors}
    StrCpy $1 '$1 /S'
  ${EndIf}
  ; NSIS takes /D off its own copy of the command line and leaves $INSTDIR
  ; empty when the drive is missing, which would install to the default place
  ; as if nothing had been asked for. The "\." keeps a trailing backslash from
  ; escaping the quote.
  System::Call 'kernel32::GetCommandLine() t.r2'
  ClearErrors
  ${GetOptions} $2 "/D=" $3
  ${IfNot} ${Errors}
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
