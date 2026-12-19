; OST Tracker NSIS installer (invoked from build.ps1)
; makensis /DARCH=x64 /DOUT=out\app-x64 /DVERSION=0.1.0 installer.nsi

!ifndef VERSION
!define VERSION "0.1.0"
!endif
!ifndef ARCH
!define ARCH "x64"
!endif
!ifndef OUT
!define OUT "out\app-x64"
!endif
!ifndef OUTFILE
!define OUTFILE "OSTTracker-${ARCH}-setup.exe"
!endif

; The uninstaller deletes only the files listed here, generated from ${OUT}.
; build.ps1 stages a Python runtime there; /DPYTHON=... overrides it, and plain
; "python" covers cross-arch builds where the staged one cannot run.
!ifndef PYTHON
!define PYTHON "${OUT}\python-runtime\python.exe"
!endif
!define UNINSTALL_LIST "${OUT}.uninstall.nsh"
!system 'call "${PYTHON}" -I -B "${__FILEDIR__}\uninstall_list.py" "${OUT}" "${UNINSTALL_LIST}" || python -I -B "${__FILEDIR__}\uninstall_list.py" "${OUT}" "${UNINSTALL_LIST}"' = 0

Name "OST Tracker"
OutFile "${OUTFILE}"
InstallDir "$LOCALAPPDATA\Programs\OstTracker"
RequestExecutionLevel user
Unicode true

Page directory
Page instfiles
UninstPage uninstConfirm
UninstPage instfiles

Section "Install"
  SetOutPath "$INSTDIR"
  File /r "${OUT}\*.*"
  WriteUninstaller "$INSTDIR\Uninstall.exe"
  CreateShortcut "$DESKTOP\OST Tracker.lnk" "$INSTDIR\OSTTracker.exe"
  CreateShortcut "$SMPROGRAMS\OST Tracker.lnk" "$INSTDIR\OSTTracker.exe"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\OstTracker" "DisplayName" "OST Tracker"
  WriteRegStr HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\OstTracker" "UninstallString" "$INSTDIR\Uninstall.exe"
SectionEnd

Section "Uninstall"
  ; The install folder is user-chosen and may hold other things: never remove
  ; it recursively.
  !include "${UNINSTALL_LIST}"
  Delete "$INSTDIR\Uninstall.exe"
  RMDir "$INSTDIR"
  Delete "$DESKTOP\OST Tracker.lnk"
  Delete "$SMPROGRAMS\OST Tracker.lnk"
  DeleteRegKey HKCU "Software\Microsoft\Windows\CurrentVersion\Uninstall\OstTracker"
SectionEnd
