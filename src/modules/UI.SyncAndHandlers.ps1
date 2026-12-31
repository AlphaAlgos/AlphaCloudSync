# ==============================================================================
# AlphaCloudSync Module: UI.SyncAndHandlers (Sequential Sync Engine, Live Auto-Sync Timer, Event Handlers & Dark Modals)
# ==============================================================================

# SEQUENTIAL FOLDER-BY-FOLDER SYNC ENGINE + WEIGHTED OVERALL PROGRESS
# ==============================================================================
function Translate-RcloneAction {
    param([string]$RawAct)
    switch ($RawAct) {
        "Copied (new)"               { return (L "feedActCopiedNew") }
        "Copied (replaced existing)" { return (L "feedActCopiedReplaced") }
        "Updated"                    { return (L "feedActUpdated") }
        "Moved (server-side)"        { return (L "feedActMoved") }
        "Deleted"                    { return (L "feedActDeleted") }
        default                      { return $RawAct }
    }
}

function Invoke-PauseOrStopSync {
    $syncRem = if (-not [string]::IsNullOrWhiteSpace($script:SyncingRemote)) { $script:SyncingRemote } else { $script:ActiveRemote }
    $rt = Get-AccountRuntime -TargetRemote $syncRem
    $script:JobQueue.Clear()
    $script:PendingAutoSyncFolders = @()
    $script:WasPausedByUser = $true
    $rt.WasPausedByUser = $true
    if ($null -ne $script:ActiveProcess -and -not $script:ActiveProcess.HasExited) {
        Stop-Process -Id $script:ActiveProcess.Id -Force -ErrorAction SilentlyContinue
        $script:ActiveProcess = $null
    }
    if ($script:ActiveJobLogFile -and (Test-Path -LiteralPath $script:ActiveJobLogFile)) {
        Remove-Item -LiteralPath $script:ActiveJobLogFile -Force -ErrorAction SilentlyContinue
    }
    if ($script:ActiveFilesFromFile -and (Test-Path -LiteralPath $script:ActiveFilesFromFile)) {
        Remove-Item -LiteralPath $script:ActiveFilesFromFile -Force -ErrorAction SilentlyContinue
        $script:ActiveFilesFromFile = $null
    }
    $rt.CountersText     = LF "countersCompleted" @($rt.UploadedCount)
    $rt.LiveTransferText = L "statusStopped"
    if (-not $script:IsGloballyPaused) { $script:TrayIcon.Text = "AlphaCloudSync v$AppVersion" }
    if ($null -ne $script:WatchHub) { $script:WatchHub.Paused = $script:IsGloballyPaused }
    Set-SyncControlsRunningState -Running $false
    Write-StudioLog -Msg "[PAUSED] Sync paused/stopped cleanly by user." -TargetRemote $syncRem
    Update-SidebarSingleAccountCard -TargetRemote $syncRem
    Update-CloudIslandDisplay
}

function Start-NextStudioJob {
    if ($script:JobQueue.Count -eq 0) {
        $syncRem = if (-not [string]::IsNullOrWhiteSpace($script:SyncingRemote)) { $script:SyncingRemote } else { $script:ActiveRemote }
        $rt = Get-AccountRuntime -TargetRemote $syncRem
        $script:WasPausedByUser = $false; $script:LastOverallPct = 100.0; $script:LastSpeedTxt = ""; $script:LastEtaTxt = ""
        $rt.WasPausedByUser = $false; $rt.LastOverallPct = 100.0; $rt.LastSpeedTxt = ""; $rt.LastEtaTxt = ""
        $rt.ProgressPctText  = "100.0%"
        $rt.LiveTransferText = L "statusCompleted"

        $isPreviewMode = ($script:LastBatchMode -in @("DryRun", "RestorePreview"))
        $isRestoreMode = ($script:LastBatchMode -eq "Restore")
        $totalSynced   = $rt.UploadedCount + $rt.ArchivedCount
        $doneStamp     = "$((Get-Date).ToString('dd/MM')) $(Format-Time12h -DateTime (Get-Date))"

        if ($isPreviewMode) {
            $previewRowsSnap = @($rt.ActivityItems | Where-Object { $null -ne $_ -and $_.PSObject.Properties["Priority"] -and [int]$_.Priority -eq 2 -and $_.PSObject.Properties["IsPreview"] -and [bool]$_.IsPreview })
            $savedSum = Save-AccountLastSummary -TargetRemote $syncRem -Mode $script:LastBatchMode -PendingCount $rt.PreviewCount -UploadedCount 0 -ArchivedCount 0 -ProgressPct 100.0 -CompletedAt $doneStamp -PreviewItems $previewRowsSnap -RecentLogText ($rt.LogBuilder.ToString())
            if ($null -ne $savedSum) {
                $rt.LastSummary = $savedSum
                Format-AccountLastSummaryIntoRuntime -Runtime $rt
            } else {
                $rt.CountersText = LF "countersPreviewDone" @($rt.PreviewCount)
            }
        } else {
            # Persist sync summary on manual sync/restore, or when real-time auto-sync actually transferred files
            if (-not $script:LastBatchIsAuto -or $totalSynced -gt 0) {
                $savedSum = Save-AccountLastSummary -TargetRemote $syncRem -Mode $script:LastBatchMode -PendingCount 0 -UploadedCount $rt.UploadedCount -ArchivedCount $rt.ArchivedCount -ProgressPct 100.0 -CompletedAt $doneStamp -PreviewItems @() -RecentLogText ($rt.LogBuilder.ToString())
                if ($null -ne $savedSum) {
                    $rt.LastSummary = $savedSum
                    Format-AccountLastSummaryIntoRuntime -Runtime $rt
                } else {
                    $rt.CountersText = LF "countersCompleted" @($totalSynced)
                }
            } else {
                $rt.CountersText = LF "countersCompleted" @($totalSynced)
            }
        }
        if (-not $script:IsGloballyPaused) { $script:TrayIcon.Text = "AlphaCloudSync v$AppVersion" }
        if ($null -ne $script:WatchHub) {
            if ($isRestoreMode) {
                $script:WatchHub.ClearPending()
                $script:WatchResumeAfterUtc = [datetime]::UtcNow.AddSeconds(2.5)
            }
            $script:WatchHub.Paused = $script:IsGloballyPaused
        }
        Set-SyncControlsRunningState -Running $false
        Write-StudioLog -Msg "=== ALL QUEUED FOLDERS COMPLETED (100%) ===" -TargetRemote $syncRem
        Save-BackupHealth -Mode "GUI-$($script:LastBatchMode)" -Status "PASS" -ExitCode 0 -FoldersProcessed $script:BatchTotalFolders -Summary "Completed $($script:BatchTotalFolders) folder(s), uploaded=$($rt.UploadedCount), archived=$($rt.ArchivedCount), preview=$($rt.PreviewCount)." -TargetRemote $syncRem
        if ($syncRem -eq $script:ActiveRemote -and -not $isPreviewMode) { Update-DriveQuotaDisplay }
        $dispDone = Get-AccountDisplayLabel -TargetRemote $syncRem
        if ($isPreviewMode) {
            Show-TrayToast -Title (L "toastPreviewDoneTitle" "Preview Completed") -Body (LF "toastPreviewDoneBody" @($rt.PreviewCount, $dispDone)) -Category "Manual" -Sound "PreviewComplete"
        } elseif ($isRestoreMode) {
            Show-TrayToast -Title (L "toastRestoreDoneTitle" "Safe Restore Completed") -Body (LF "toastRestoreDoneBody" @($rt.UploadedCount, $dispDone)) -Category "Manual"
        } elseif ($script:LastBatchIsAuto) {
            # Silent Auto-Sync: ONLY show a notification when real files were uploaded/archived (NEVER spam "0 file(s)"!)
            if ($totalSynced -gt 0 -and -not $script:BatchHadError) {
                Show-TrayToast -Title (L "toastSyncDoneTitle") -Body (LF "toastSyncDoneBody" @($totalSynced, $dispDone)) -Category "AutoSync" -Sound "UploadComplete"
            }
        } else {
            if (-not $script:BatchHadError) {
                Show-TrayToast -Title (L "toastSyncDoneTitle") -Body (LF "toastSyncDoneBody" @($totalSynced, $dispDone)) -Category "Manual" -Sound "UploadComplete"
            }
        }
        Update-SidebarSingleAccountCard -TargetRemote $syncRem
        Update-CloudIslandDisplay
        return
    }

    $job = $script:JobQueue.Dequeue()
    $syncRem = if (-not [string]::IsNullOrWhiteSpace($job.Remote)) { $job.Remote } else { $script:ActiveRemote }
    $script:SyncingRemote = $syncRem
    $rt = Get-AccountRuntime -TargetRemote $syncRem
    $script:BatchCurrentIndex++
    $script:BatchCurrentWeight  = [double]$job.Weight
    $script:CurrentFolder       = $job.FolderName
    $script:CurrentFolderPath   = $job.LocalPath
    $script:CurrentJobExpectedListed = if ($job.PSObject.Properties["ExpectedListed"] -and [int]$job.ExpectedListed -gt 0) { [int]$job.ExpectedListed } else { 0 }
    $script:CurrentJobLastListed = 0
    $script:CurrentJobScanPeakPct = 0.0
    $script:ActiveJobLogFile    = $job.LogFile
    $script:ActiveFilesFromFile = if ($job.PSObject.Properties["FilesFromFile"]) { $job.FilesFromFile } else { $null }
    $script:ActiveTargetFiles   = if ($job.PSObject.Properties["TargetFiles"])   { $job.TargetFiles }   else { $null }
    $script:SeenLogLines.Clear()

    $basePct = Compute-OverallBatchProgress -CompletedWeight $script:BatchCompletedWeight -CurrentWeight $script:BatchCurrentWeight -TotalWeight $script:BatchTotalWeight -CurrentFolderPct 0.0
    $script:LastOverallPct = $basePct
    $rt.LastOverallPct    = $basePct
    $rt.BatchCurrentIndex = $script:BatchCurrentIndex
    $rt.BatchTotalFolders = $script:BatchTotalFolders
    $rt.CurrentFolder     = $job.FolderName
    $rt.ProgressPctText   = LF "progressScanning" @((Wrap-Ltr ("{0:N1}" -f $basePct)))
    $rt.LiveTransferText  = LF "liveFolderBanner" @($script:BatchCurrentIndex, $script:BatchTotalFolders, (Wrap-Ltr $job.FolderName), $job.Title)
    $remPrefix = if ($job.PSObject.Properties["TargetMode"] -and $job.TargetMode -eq "My Computer") { "" } else { "My Drive/" }
    Write-StudioLog -Msg ">>> [$($script:BatchCurrentIndex)/$($script:BatchTotalFolders)] Starting $($job.Title): $($job.LocalPath) <==> ${remPrefix}$($job.RemotePath)" -TargetRemote $syncRem

    if (Test-Path -LiteralPath $job.LogFile) { Remove-Item -LiteralPath $job.LogFile -Force -ErrorAction SilentlyContinue }

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $RcloneExe; $psi.Arguments = $job.Arguments; $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $script:ActiveProcess = [System.Diagnostics.Process]::Start($psi)
    Set-SyncControlsRunningState -Running $true
    Update-SidebarSingleAccountCard -TargetRemote $syncRem
}

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(850)
$timer.Add_Tick({
    try {
        # Auto-dismiss completed/archived rows from the live queue after 3.5s; full history remains in the application log file.
        $nowTick = [datetime]::UtcNow
        $activeRtAcc = Get-AccountRuntime -TargetRemote $script:ActiveRemote
        $dismissAnchor = $null
        $dismissTouchedActive = $false
        foreach ($rtAcc in $script:AccountRuntimeMap.Values) {
            for ($ai = $rtAcc.ActivityItems.Count - 1; $ai -ge 0; $ai--) {
                $aRow = $rtAcc.ActivityItems[$ai]
                if ($null -ne $aRow -and $aRow.PSObject.Properties["CompletedUtc"] -and $null -ne $aRow.CompletedUtc) {
                    if (($nowTick - [datetime]$aRow.CompletedUtc).TotalSeconds -ge 3.5) {
                        if (-not $dismissTouchedActive -and [object]::ReferenceEquals($rtAcc, $activeRtAcc)) {
                            $dismissAnchor = Get-ActivityScrollAnchor
                            $dismissTouchedActive = $true
                        }
                        $rtAcc.ActivityItems.RemoveAt($ai)
                    }
                }
            }
        }
        # Never let a disappearing completed row slide the queue under the user's cursor
        if ($dismissTouchedActive) { Restore-ActivityScrollAnchor -Anchor $dismissAnchor }

        # Instantly surface newly detected file changes/deletions into the Activity Queue with exact status!
        if ($script:AutoWatchEnabled -and -not $script:IsGloballyPaused -and $null -ne $script:WatchHub -and [datetime]::UtcNow -ge $script:WatchResumeAfterUtc) {
            $recentEvs = @($script:WatchHub.PopRecentFileEvents())
            if ($recentEvs.Count -gt 0) {
                $curFoldersMap = @{}
                foreach ($cf in @(Get-SyncFolders -TargetRemote $script:ActiveRemote)) {
                    if ($cf -and $cf.Enabled -ne $false -and -not [string]::IsNullOrWhiteSpace($cf.LocalPath)) {
                        $normK = if ($cf.LocalPath.Length -gt 3) { $cf.LocalPath.TrimEnd('\') } else { $cf.LocalPath }
                        $curFoldersMap[$normK.ToLowerInvariant()] = $cf.Name
                    }
                }
                $cfgW = Get-Settings
                $rCfgW = Get-AccountRulesConfig -TargetRemote $script:ActiveRemote
                $mtimeW = if ($rCfgW.UseJsonRules -and -not [string]::IsNullOrWhiteSpace($rCfgW.JsonRulesPath) -and (Test-Path -LiteralPath $rCfgW.JsonRulesPath -PathType Leaf)) {
                    (Get-Item -LiteralPath $rCfgW.JsonRulesPath).LastWriteTimeUtc.Ticks
                } else { 0 }
                $cacheKeyW = "$($script:ActiveRemote)|$($rCfgW.UseJsonRules)|$($rCfgW.JsonRulesPath)|$mtimeW"
                if ($script:WatchExcludeCacheKey -ne $cacheKeyW) {
                    $exW = Build-SafeExcludeFile -TargetRemote $script:ActiveRemote
                    $script:WatchExcludeCacheLines = if ($exW.Enabled -and $exW.PSObject.Properties["Lines"]) { @($exW.Lines) } else { @() }
                    $script:WatchExcludeCacheKey = $cacheKeyW
                }
                $exLinesW = $script:WatchExcludeCacheLines
                $qState = L "feedStateQueued" "Queued"
                $qDet   = L "feedActQueuedChange" "Pending auto-sync"
                $delSt  = L "feedStateDeleteSync" "Delete Sync"
                $renSt  = L "feedStateRenameSync" "Rename Sync"
                foreach ($ev in $recentEvs) {
                    $kRoot = if ($ev.FolderRoot.Length -gt 3) { $ev.FolderRoot.TrimEnd('\').ToLowerInvariant() } else { $ev.FolderRoot.ToLowerInvariant() }
                    if ($curFoldersMap.ContainsKey($kRoot) -and -not [string]::IsNullOrWhiteSpace($ev.RelPath)) {
                        if (Test-RelPathExcludedByRules -RelPath $ev.RelPath -ExcludeLines $exLinesW -ExcludeDesktopIni ([bool]$cfgW.ShowFolderBadges)) { continue }
                        $fDisplay = "$($curFoldersMap[$kRoot])/$($ev.RelPath)"
                        if ($ev.Kind -eq "Deleted") {
                            if ($cfgW.DeletePolicy -eq "Copy-Only") {
                                Add-FileActivityRow -State $delSt -FileName $fDisplay -Details (L "feedActKeptCopyOnly" "Deleted locally (kept on Drive)") -TargetRemote $script:ActiveRemote -Priority 1 -BrushHex "#FB7185"
                            } elseif ($cfgW.DeletePolicy -eq "Strict Mirror") {
                                Add-FileActivityRow -State $delSt -FileName $fDisplay -Details (L "feedActPendingDelete" "Pending cloud deletion") -TargetRemote $script:ActiveRemote -Priority 2 -BrushHex "#FB7185"
                            } else {
                                Add-FileActivityRow -State $delSt -FileName $fDisplay -Details (L "feedActPendingArchive" "Pending cloud archive") -TargetRemote $script:ActiveRemote -Priority 2 -BrushHex "#FB7185"
                            }
                        } elseif ($ev.Kind -eq "Renamed") {
                            Add-FileActivityRow -State $renSt -FileName $fDisplay -Details $qDet -TargetRemote $script:ActiveRemote -Priority 2 -BrushHex "#C084FC"
                        } else {
                            Add-FileActivityRow -State $qState -FileName $fDisplay -Details $qDet -TargetRemote $script:ActiveRemote -Priority 2 -BrushHex "#94A3B8"
                        }
                    }
                }
            }
        }

        if ($null -ne $script:ActiveProcess) {
            $syncRem = if (-not [string]::IsNullOrWhiteSpace($script:SyncingRemote)) { $script:SyncingRemote } else { $script:ActiveRemote }
            $rt = Get-AccountRuntime -TargetRemote $syncRem
            $lines = Read-Utf8TailLines -Path $script:ActiveJobLogFile -MaxLines 85
            $activeUploading = 0; $activeChecking = 0; $bytesRatioTxt = ""; $speedTxt = ""; $etaTxt = ""; $bytePct = -1.0; $filesDone = -1; $filesTotal = -1
            $listedCount = 0; $checksDone = 0; $checksTotal = 0; $checksPct = -1.0; $elapsedTxt = ""
            $lastTransferringIdx = -1; $lastCheckingIdx = -1

            for ($li = 0; $li -lt $lines.Count; $li++) {
                $clean = $lines[$li].Trim()
                if ([string]::IsNullOrWhiteSpace($clean)) { continue }
                if ($clean -match 'INFO\s*:\s*(.+?):\s*(Copied \(new\)|Copied \(replaced existing\)|Updated|Moved \(server-side\)|Deleted)') {
                    $fName = $Matches[1].Trim(); $act = $Matches[2].Trim(); $key = "$fName|$act"
                    if (-not $script:SeenLogLines.ContainsKey($key)) {
                        $script:SeenLogLines[$key] = $true
                        $isArch = ($act -match 'Deleted|Moved')
                        $stateLabel = if ($isArch) { L "feedStateArchived" } else { L "feedStateUploaded" }
                        $stateClr   = if ($isArch) { "#FBBF24" } else { "#4ADE80" }
                        if ($isArch) { $rt.ArchivedCount++ } else { $script:UploadedCount++; $rt.UploadedCount++ }
                        Add-FileActivityRow -State $stateLabel -FileName "$($script:CurrentFolder)/$fName" -Details (Translate-RcloneAction $act) -TargetRemote $syncRem -Priority 1 -BrushHex $stateClr -ProgressPct $(if ($isArch) { -1 } else { 100 })
                        Write-StudioLog -Msg "[$(if ($isArch) { 'ARCHIVED' } else { 'UPLOADED' })] $($script:CurrentFolder)/$fName ($act)" -TargetRemote $syncRem
                    }
                } elseif ($clean -match 'NOTICE:\s*(.+?):\s*Skipped (copy|update|delete|move) as --dry-run is set') {
                    $fName = $Matches[1].Trim(); $op = $Matches[2].Trim(); $key = "$fName|preview|$op"
                    if (-not $script:SeenLogLines.ContainsKey($key)) {
                        $script:SeenLogLines[$key] = $true
                        $rt.PreviewCount++
                        $det = switch ($op) { "update" { L "feedActWillUpdate" } "delete" { L "feedActWillDelete" } "move" { L "feedActMoved" } default { L "feedActWillCopy" } }
                        Add-FileActivityRow -State (L "feedStatePreview") -FileName "$($script:CurrentFolder)/$fName" -Details $det -TargetRemote $syncRem -Priority 2 -IsPreview
                    }
                } elseif ($clean -match '^Transferring:') {
                    $lastTransferringIdx = $li
                } elseif ($clean -match '^Checking:') {
                    $lastCheckingIdx = $li
                } elseif ($clean -match '^Checks:\s+(\d+)\s*/\s*(\d+),\s*(\d+)%(?:,\s*Listed\s+(\d+))?') {
                    $checksDone = [int]$Matches[1]; $checksTotal = [int]$Matches[2]; $checksPct = [double]$Matches[3]
                    if ($Matches[4]) { $listedCount = [int]$Matches[4] }
                } elseif ($clean -match '^Checks:\s+(\d+)\s*/\s*(\d+),\s*-(?:,\s*Listed\s+(\d+))?') {
                    $checksDone = [int]$Matches[1]; $checksTotal = [int]$Matches[2]; $checksPct = -1.0
                    if ($Matches[3]) { $listedCount = [int]$Matches[3] }
                } elseif ($clean -match '^Elapsed time:\s*(.+)$') {
                    $elapsedTxt = $Matches[1].Trim()
                } elseif ($clean -match 'Transferred:\s+([^/]+/\s*[^,]+),\s*(\d+)%,\s*([^,]+/s),\s*ETA\s*(.+)$') {
                    $bytesRatioTxt = $Matches[1].Trim(); $bytePct = [double]$Matches[2]; $speedTxt = $Matches[3].Trim(); $etaTxt = $Matches[4].Trim()
                } elseif ($clean -match 'Transferred:\s+(\d+)\s*/\s*(\d+),\s*(\d+)%') {
                    $filesDone = [int]$Matches[1]; $filesTotal = [int]$Matches[2]
                }
            }
            if ($listedCount -gt $script:CurrentJobLastListed) { $script:CurrentJobLastListed = $listedCount }
            if ($lastCheckingIdx -ge 0) {
                for ($ci = $lastCheckingIdx + 1; $ci -lt $lines.Count; $ci++) {
                    $cLine = $lines[$ci].Trim()
                    if ([string]::IsNullOrWhiteSpace($cLine) -or $cLine -notmatch '^\*\s+') { break }
                    $activeChecking++
                }
            }

            # Parse ONLY the single latest Transferring: snapshot so historical stats blocks
            # inside the 85-line tail never inflate active counts or resurrect finished rows.
            $latestActiveNames = New-Object 'System.Collections.Generic.List[string]'
            $seenActiveInTick  = @{}
            if ($lastTransferringIdx -ge 0) {
                for ($ti = $lastTransferringIdx + 1; $ti -lt $lines.Count; $ti++) {
                    $tClean = $lines[$ti].Trim()
                    if ([string]::IsNullOrWhiteSpace($tClean)) { continue }
                    if ($tClean -notmatch '^\*\s+(.+?):\s*(\d+)%\s*/([^,]+),\s*([^,]+)') { break }
                    $fName = ($Matches[1].Trim() -replace ([char]0x2026), '...'); $fPct = $Matches[2]; $fSpd = $Matches[4].Trim()
                    $fullDisp = "$($script:CurrentFolder)/$fName"
                    $dedupK = $fullDisp.ToLowerInvariant()
                    if ($seenActiveInTick.ContainsKey($dedupK)) { continue }
                    $seenActiveInTick[$dedupK] = $true
                    $displaySpeed = $fSpd
                    if ($displaySpeed -match '^0(?:\.0+)?\s*(?:B/s|Bytes/s)$') { $displaySpeed = "" }
                    # rclone's byte counter may reach 100% before Drive commits every file.
                    # Keep the row active until the authoritative Copied/Updated log arrives.
                    if ([int]$fPct -lt 100 -or -not $script:ActiveProcess.HasExited) {
                        $activeUploading++
                        [void]$latestActiveNames.Add($fullDisp)
                        $displayPct = [math]::Min(99.9, [double]$fPct)
                        Add-FileActivityRow -State (L "feedStateUploading") -FileName $fullDisp -Details $(if ($displaySpeed) { Wrap-Ltr $displaySpeed } else { "" }) -TargetRemote $syncRem -Priority 0 -FromStats -ProgressPct $displayPct
                    } else {
                        Add-FileActivityRow -State (L "feedStateUploaded") -FileName $fullDisp -Details $(if ($displaySpeed) { Wrap-Ltr $displaySpeed } else { "" }) -TargetRemote $syncRem -Priority 1 -FromStats -ProgressPct 100
                    }
                }
            }

            # Retire stale Priority-0 rows from the current folder that are no longer in rclone's latest active snapshot.
            if ($lastTransferringIdx -ge 0 -and -not [string]::IsNullOrWhiteSpace($script:CurrentFolder)) {
                $curPrefix = "$($script:CurrentFolder)/"
                for ($ri = $rt.ActivityItems.Count - 1; $ri -ge 0; $ri--) {
                    $rowItem = $rt.ActivityItems[$ri]
                    if ($rowItem.Priority -ne 0) { continue }
                    if (-not ([string]$rowItem.FileName).StartsWith($curPrefix, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
                    $stillActive = $false
                    foreach ($actName in $latestActiveNames) {
                        if (Test-ActivityRowPathMatch -ExistingPath ([string]$rowItem.FileName) -IncomingPath $actName) {
                            $stillActive = $true; break
                        }
                    }
                    if (-not $stillActive) {
                        $rt.ActivityItems.RemoveAt($ri)
                    }
                }
            }

            $folderPct = -1.0
            $livePhase = "Starting"
            $isPreviewOnlyJob = ($script:LastBatchMode -in @("DryRun", "RestorePreview"))
            if ($filesTotal -gt 0 -and $filesDone -ge 0) {
                $livePhase = "Transfer"
                $filePctExact = [math]::Round(($filesDone / [double]$filesTotal) * 100.0, 1)
                $folderPct = if ($bytePct -ge 0) { [math]::Round([double]$bytePct, 1) } else { $filePctExact }
                if ($folderPct -gt 99.9 -and $filesDone -lt $filesTotal) { $folderPct = 99.9 }
                if ($script:CurrentJobScanPeakPct -gt 0) {
                    $folderPct = [math]::Round($script:CurrentJobScanPeakPct + ((100.0 - $script:CurrentJobScanPeakPct) * ($folderPct / 100.0)), 1)
                }
                $script:LastFilesSummary = "$filesDone / $filesTotal"
                $rt.LastFilesSummary = $script:LastFilesSummary
                $rt.CountersText = LF "countersProgress" @((Wrap-Ltr "$filesDone / $filesTotal"), $activeUploading)
            } elseif ($bytePct -ge 0) {
                $livePhase = "Transfer"
                $folderPct = $bytePct
                if ($script:CurrentJobScanPeakPct -gt 0) {
                    $folderPct = [math]::Round($script:CurrentJobScanPeakPct + ((100.0 - $script:CurrentJobScanPeakPct) * ($folderPct / 100.0)), 1)
                }
                $script:LastFilesSummary = "$($rt.UploadedCount)"
                $rt.LastFilesSummary = $script:LastFilesSummary
                $rt.CountersText = LF "countersProgress" @($rt.UploadedCount, $activeUploading)
            } else {
                $scanRes = Compute-LiveFolderProgress -ListedCount $script:CurrentJobLastListed -ExpectedListed $script:CurrentJobExpectedListed -ChecksDone $checksDone -ChecksTotal $checksTotal -ChecksPct $checksPct -FilesDone $filesDone -FilesTotal $filesTotal -BytePct $bytePct -PreviousScanPeakPct $script:CurrentJobScanPeakPct -IsPreviewOnly $isPreviewOnlyJob -ProcessExited ([bool]$script:ActiveProcess.HasExited)
                $livePhase = $scanRes.Phase
                $script:CurrentJobScanPeakPct = [double]$scanRes.ScanPeakPct
                if ($scanRes.FolderPct -ge 0) { $folderPct = [double]$scanRes.FolderPct }
                $elapsedDisp = if (-not [string]::IsNullOrWhiteSpace($elapsedTxt)) { $elapsedTxt } else { "0s" }
                if ($livePhase -eq "Checking") {
                    $rt.CountersText = LF "countersChecking" @((Wrap-Ltr "$checksDone / $checksTotal"), $activeChecking)
                } elseif ($livePhase -eq "Indexing") {
                    $rt.CountersText = LF "countersIndexing" @((Wrap-Ltr ("{0:N0}" -f $script:CurrentJobLastListed)), (Wrap-Ltr $elapsedDisp))
                } else {
                    $shownCnt = if ($isPreviewOnlyJob) { $rt.PreviewCount } else { $rt.UploadedCount }
                    $rt.CountersText = LF "countersProgress" @($shownCnt, $activeUploading)
                }
            }

            # Total bytes are not proof that Drive has committed all uploads. Keep
            # folder and batch progress below 100 until rclone exits successfully.
            if (-not $script:ActiveProcess.HasExited -and $folderPct -ge 100.0) { $folderPct = 99.9 }

            $folderTag = LF "islandFolderProgress" @($script:BatchCurrentIndex, [math]::Max(1, $script:BatchTotalFolders), (Wrap-Ltr $script:CurrentFolder))
            if ($folderPct -ge 0) {
                $overallPct = Compute-OverallBatchProgress -CompletedWeight $script:BatchCompletedWeight -CurrentWeight $script:BatchCurrentWeight -TotalWeight $script:BatchTotalWeight -CurrentFolderPct $folderPct
                $script:LastOverallPct = $overallPct
                $rt.LastOverallPct = $overallPct
                if ($livePhase -eq "Checking") {
                    $rt.ProgressPctText = LF "progressChecking" @((Wrap-Ltr ("{0:N1}" -f $overallPct)), (Wrap-Ltr "$checksDone / $checksTotal"))
                } elseif ($livePhase -eq "Indexing") {
                    $rt.ProgressPctText = LF "progressIndexing" @((Wrap-Ltr ("{0:N1}" -f $overallPct)))
                } else {
                    $rt.ProgressPctText = ("{0:N1}%" -f $overallPct)
                }
                $trayTxt = "AlphaCloudSync $([math]::Round($overallPct))% ($($script:BatchCurrentIndex)/$($script:BatchTotalFolders))"
                if ($trayTxt.Length -le 63) { $script:TrayIcon.Text = $trayTxt }
            }
            if (-not [string]::IsNullOrWhiteSpace($bytesRatioTxt)) {
                $script:LastSpeedTxt = $speedTxt; $script:LastEtaTxt = $etaTxt
                $rt.LastSpeedTxt = $speedTxt; $rt.LastEtaTxt = $etaTxt
                $rt.LiveTransferText = LF "liveTransferMeta" @($folderTag, (Wrap-Ltr $bytesRatioTxt), (Wrap-Ltr $speedTxt), (Wrap-Ltr $etaTxt))
            } elseif ($livePhase -eq "Checking") {
                $chkPctShow = if ($checksPct -ge 0) { [int]$checksPct } elseif ($checksTotal -gt 0) { [math]::Round(($checksDone / [double]$checksTotal) * 100) } else { 0 }
                $elapsedDisp = if (-not [string]::IsNullOrWhiteSpace($elapsedTxt)) { $elapsedTxt } else { "0s" }
                $rt.LiveTransferText = LF "liveCheckMeta" @($folderTag, (Wrap-Ltr "$checksDone / $checksTotal"), (Wrap-Ltr "$chkPctShow"), (Wrap-Ltr $elapsedDisp))
            } elseif ($livePhase -eq "Indexing") {
                $elapsedDisp = if (-not [string]::IsNullOrWhiteSpace($elapsedTxt)) { $elapsedTxt } else { "0s" }
                $rt.LiveTransferText = LF "liveScanMeta" @($folderTag, (Wrap-Ltr ("{0:N0}" -f $script:CurrentJobLastListed)), (Wrap-Ltr $elapsedDisp))
            }

            if ($syncRem -eq $script:ActiveRemote) {
                $BarSyncProgress.Value  = [math]::Max(0.0, [double]$rt.LastOverallPct)
                $TxtProgressPct.Text    = $rt.ProgressPctText
                $TxtUploadCounters.Text = $rt.CountersText
                $TxtLiveTransfer.Text   = $rt.LiveTransferText
            }
            Update-SidebarSingleAccountCard -TargetRemote $syncRem
            Update-CloudIslandDisplay

            if ($script:ActiveProcess.HasExited) {
                $code = $script:ActiveProcess.ExitCode; $script:ActiveProcess = $null
                $script:BatchCompletedWeight += $script:BatchCurrentWeight
                $errDetail = ""
                if ($script:ActiveJobLogFile -and (Test-Path -LiteralPath $script:ActiveJobLogFile)) {
                    # Full authoritative scan of the completed job log before deletion so fast bursts
                    # (>85 lines or trailing directory-mtime notices) NEVER drop uploaded/previewed file counts!
                    $fsAll = $null; $srAll = $null
                    try {
                        $fsAll = New-Object System.IO.FileStream($script:ActiveJobLogFile, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                        $srAll = New-Object System.IO.StreamReader($fsAll, [System.Text.Encoding]::UTF8)
                        $addedFinalPreviewUi = 0
                        while (-not $srAll.EndOfStream) {
                            $rawL = $srAll.ReadLine()
                            if ([string]::IsNullOrWhiteSpace($rawL)) { continue }
                            $cl = $rawL.Trim()
                            if ($cl -match 'INFO\s*:\s*(.+?):\s*(Copied \(new\)|Copied \(replaced existing\)|Updated|Moved \(server-side\)|Deleted)') {
                                $fN = $Matches[1].Trim(); $aT = $Matches[2].Trim(); $kN = "$fN|$aT"
                                if (-not $script:SeenLogLines.ContainsKey($kN)) {
                                    $script:SeenLogLines[$kN] = $true
                                    $isAr = ($aT -match 'Deleted|Moved')
                                    if ($isAr) { $rt.ArchivedCount++ } else { $script:UploadedCount++; $rt.UploadedCount++ }
                                    Write-StudioLog -Msg "[$(if ($isAr) { 'ARCHIVED' } else { 'UPLOADED' })] $($script:CurrentFolder)/$fN ($aT)" -TargetRemote $syncRem
                                }
                            } elseif ($cl -match 'NOTICE:\s*(.+?):\s*Skipped (copy|update|delete|move) as --dry-run is set') {
                                $fN = $Matches[1].Trim(); $opN = $Matches[2].Trim(); $kN = "$fN|preview|$opN"
                                if (-not $script:SeenLogLines.ContainsKey($kN)) {
                                    $script:SeenLogLines[$kN] = $true
                                    $rt.PreviewCount++
                                    if ($addedFinalPreviewUi -lt 200) {
                                        $addedFinalPreviewUi++
                                        $detN = switch ($opN) { "update" { L "feedActWillUpdate" } "delete" { L "feedActWillDelete" } "move" { L "feedActMoved" } default { L "feedActWillCopy" } }
                                        Add-FileActivityRow -State (L "feedStatePreview") -FileName "$($script:CurrentFolder)/$fN" -Details $detN -TargetRemote $syncRem -Priority 2 -IsPreview
                                    }
                                }
                            } elseif ($cl -match 'Listed\s+(\d+)') {
                                $parsedL = [int]$Matches[1]
                                if ($parsedL -gt $script:CurrentJobLastListed) { $script:CurrentJobLastListed = $parsedL }
                            } elseif ($code -ne 0 -and $cl -match 'ERROR|CRITICAL|Fatal|Failed') {
                                $errDetail = $cl
                            }
                        }
                    } catch {} finally {
                        if ($null -ne $srAll) { try { $srAll.Dispose() } catch {} }
                        if ($null -ne $fsAll) { try { $fsAll.Dispose() } catch {} }
                    }
                    Remove-Item -LiteralPath $script:ActiveJobLogFile -Force -ErrorAction SilentlyContinue
                }
                $wasTargetedFilesSync = ($null -ne $script:ActiveFilesFromFile)
                $doneTargetFiles = $script:ActiveTargetFiles
                $script:ActiveTargetFiles = $null
                if ($script:ActiveFilesFromFile -and (Test-Path -LiteralPath $script:ActiveFilesFromFile)) {
                    Remove-Item -LiteralPath $script:ActiveFilesFromFile -Force -ErrorAction SilentlyContinue
                    $script:ActiveFilesFromFile = $null
                }
                if ($code -eq 0 -and $script:LastBatchMode -notin @("DryRun", "RestorePreview")) {
                    Complete-StuckUploadingRowsForFolder -FolderPrefix $script:CurrentFolder -TargetRemote $syncRem -ClearPendingPreview:(-not $wasTargetedFilesSync) -TargetFiles $doneTargetFiles
                }
                $friendlyErr = if ($code -ne 0) { Resolve-FriendlySyncError -FolderName $script:CurrentFolder -ExitCode $code -RawError $errDetail } else { $null }
                $folders = @(Get-SyncFolders -TargetRemote $syncRem)
                foreach ($f in $folders) {
                    $sameFolder = if (-not [string]::IsNullOrWhiteSpace($script:CurrentFolderPath)) { $f.LocalPath -ieq $script:CurrentFolderPath } else { $f.Name -eq $script:CurrentFolder }
                    if ($sameFolder) {
                        if ($code -eq 0 -and $script:CurrentJobLastListed -gt 0 -and -not $wasTargetedFilesSync) {
                            $f | Add-Member -NotePropertyName "LastListedCount" -NotePropertyValue ([int]$script:CurrentJobLastListed) -Force
                        }
                        if ($script:LastBatchMode -notin @("DryRun", "RestorePreview")) {
                            $f.LastStatus = if ($code -eq 0) { "Synced " + (Format-Time12h -DateTime (Get-Date)) } else { $friendlyErr.StatusToken }
                        }
                    }
                }
                Save-SyncFolders -Folders $folders -TargetRemote $syncRem
                if ($syncRem -eq $script:ActiveRemote) { Update-FoldersGrid }
                if ($code -eq 0) {
                    if ($script:AuthExpiredRemotes.ContainsKey($syncRem)) { $script:AuthExpiredRemotes.Remove($syncRem) }
                    $script:AuthVerifiedRemotes[$syncRem] = $true
                    Apply-HydratedAccountToUi -TargetRemote $syncRem
                    Write-StudioLog -Msg "[OK] Completed '$($script:CurrentFolder)' cleanly." -TargetRemote $syncRem
                } else {
                    $script:BatchHadError = $true
                    if ($null -ne $friendlyErr -and $friendlyErr.StatusToken -eq "Err:AuthExpired") {
                        $script:AuthExpiredRemotes[$syncRem] = $true
                        if ($script:AuthVerifiedRemotes.ContainsKey($syncRem)) { $script:AuthVerifiedRemotes.Remove($syncRem) }
                        Apply-HydratedAccountToUi -TargetRemote $syncRem
                    }
                    $errMsgLine = if (-not [string]::IsNullOrWhiteSpace($errDetail)) { "[WARN] $($friendlyErr.UserMessage) ($errDetail)" } else { "[WARN] $($friendlyErr.UserMessage)" }
                    Write-StudioLog -Msg $errMsgLine -TargetRemote $syncRem
                    Save-BackupHealth -Mode "GUI-$($script:LastBatchMode)" -Status "FAIL" -ExitCode $code -FoldersProcessed $script:BatchCurrentIndex -Summary $friendlyErr.UserMessage -TargetRemote $syncRem
                    Show-TrayToast -Title (L "toastSyncErrTitle" "AlphaCloudSync Sync Warning") -Body $friendlyErr.UserMessage -Category "Error" -Icon ([System.Windows.Forms.ToolTipIcon]::Warning)
                }
                Start-NextStudioJob
            }
        } elseif ($script:AutoWatchEnabled -and -not $script:IsGloballyPaused -and -not $script:IsSyncRunning -and $null -ne $script:WatchHub -and $script:IsSignedIn -and [datetime]::UtcNow -ge $script:WatchResumeAfterUtc) {
            $readyBatches = @($script:WatchHub.PopSettledBatches(4.0))
            if ($readyBatches.Count -gt 0) {
                foreach ($rb in $readyBatches) {
                    $existingQ = $script:PendingAutoSyncFolders | Where-Object { $_.FolderRoot -ieq $rb.FolderRoot } | Select-Object -First 1
                    if ($null -ne $existingQ) {
                        if ($rb.FullSyncRequired) { $existingQ.FullSyncRequired = $true }
                        else {
                            $merged = @($existingQ.Files) + @($rb.Files) | Sort-Object -Unique
                            $existingQ.Files = $merged
                            if ($merged.Count -gt 20) { $existingQ.FullSyncRequired = $true }
                        }
                    } else {
                        $script:PendingAutoSyncFolders += [PSCustomObject]@{ FolderRoot = $rb.FolderRoot; Files = @($rb.Files); FullSyncRequired = [bool]$rb.FullSyncRequired }
                    }
                }
            }
            if ($script:PendingAutoSyncFolders.Count -gt 0) {
                $nextAutoBatch = $script:PendingAutoSyncFolders[0]
                if ($script:PendingAutoSyncFolders.Count -gt 1) {
                    $script:PendingAutoSyncFolders = @($script:PendingAutoSyncFolders[1..($script:PendingAutoSyncFolders.Count - 1)])
                } else {
                    $script:PendingAutoSyncFolders = @()
                }
                $nextAutoPath = $nextAutoBatch.FolderRoot
                $normTarget = if ($nextAutoPath.Length -gt 3) { $nextAutoPath.TrimEnd('\') } else { $nextAutoPath }
                $enabledMatch = @(Get-SyncFolders -TargetRemote $script:ActiveRemote | Where-Object {
                    $fp = if ($_.LocalPath.Length -gt 3) { $_.LocalPath.TrimEnd('\') } else { $_.LocalPath }
                    ($_.Enabled -ne $false) -and ($fp -ieq $normTarget)
                })
                if ($enabledMatch.Count -gt 0 -and (Test-Path -LiteralPath $nextAutoPath -PathType Container)) {
                    $leafAuto = $enabledMatch[0].Name
                    if (-not $nextAutoBatch.FullSyncRequired -and @($nextAutoBatch.Files).Count -gt 0) {
                        Start-StudioBatch -Mode "Sync" -OnlyFolderPath $enabledMatch[0].LocalPath -TargetFiles @($nextAutoBatch.Files) -PreserveFeed -IsAutoSync
                    } else {
                        Write-StudioLog -Msg "[AUTO-SYNC] Detected change/delete in '$leafAuto' -- starting automatic sync..." -TargetRemote $script:ActiveRemote
                        Start-StudioBatch -Mode "Sync" -OnlyFolderPath $enabledMatch[0].LocalPath -PreserveFeed -IsAutoSync
                    }
                }
            }
        }
    } catch { Write-StudioLog "[WARN] Monitor tick error: $($_.Exception.Message)" }
})
$timer.Start()

function Start-StudioBatch {
    param([string]$Mode, [string]$OnlyFolderPath = "", [string[]]$TargetFiles = $null, [switch]$PreserveFeed, [switch]$IsAutoSync)
    if ($script:IsSyncRunning) {
        if ($script:SyncingRemote -ne $script:ActiveRemote) {
            $busyName = Get-AccountDisplayLabel -TargetRemote $script:SyncingRemote
            Write-StudioLog -Msg "[INFO] Another backup is currently running for '$busyName'. Wait for it to finish or switch to '$busyName' to pause it." -TargetRemote $script:ActiveRemote
        } else {
            Write-StudioLog -Msg "[INFO] A sync job is already running for this account." -TargetRemote $script:ActiveRemote
        }
        return
    }
    if (-not (Test-GDriveConfigured -TargetRemote $script:ActiveRemote)) {
        Show-AlphaMessageBox -Message (L "msgNotSignedInSyncBody") -Title (L "msgNotSignedInSyncTitle") -Buttons "OK" -Icon "Warning" | Out-Null
        return
    }
    Persist-GridCheckboxChanges
    $targetRem = $script:ActiveRemote
    $folders = @(Get-SyncFolders -TargetRemote $targetRem)
    if (-not [string]::IsNullOrWhiteSpace($OnlyFolderPath)) {
        $normOnly = if ($OnlyFolderPath.Length -gt 3) { $OnlyFolderPath.TrimEnd('\') } else { $OnlyFolderPath }
        $folders = @($folders | Where-Object {
            $fp = if ($_.LocalPath.Length -gt 3) { $_.LocalPath.TrimEnd('\') } else { $_.LocalPath }
            $fp -ieq $normOnly
        })
    } else {
        $folders = @($folders | Where-Object { $_.Enabled -ne $false })
    }
    if ($folders.Count -eq 0) { Write-StudioLog -Msg "[!] No enabled folders to process." -TargetRemote $targetRem; return }

    $cfg = Get-Settings
    $cfg.ComputerLabel = if ([string]::IsNullOrWhiteSpace($TxtComputerLabel.Text)) { "My Computer" } else { $TxtComputerLabel.Text.Trim() }
    Save-Settings -Obj $cfg

    $dateStamp = (Get-Date).ToString("yyyy-MM-dd_HH-mm-ss")
    $exInfo    = Build-SafeExcludeFile -TargetRemote $targetRem
    if (-not $exInfo.Valid) {
        Write-StudioLog -Msg "[ERR] Invalid exclusion rules; sync blocked to prevent unintended uploads: $($exInfo.Error)" -TargetRemote $targetRem
        return
    }
    $exFlag    = if ($exInfo.Enabled -and $exInfo.FilterFile) { "--exclude-from $(Format-WinArg $exInfo.FilterFile)" } else { "" }
    if ([bool]$cfg.ShowFolderBadges) { $exFlag = ("$exFlag --exclude `"desktop.ini`"").Trim() }
    $spdFlags  = Get-SpeedFlagsString -Preset $cfg.SpeedPreset
    $resilient = "--retries 10 --low-level-retries 20 --retries-sleep 5s --modify-window 1s"

    $queuedJobs = @()
    $hadPreCheckError = $false
    foreach ($f in $folders) {
        $effRemote = Resolve-EffectiveRemotePath -FolderItem $f
        $script:JobSeq++
        $jobLog = Join-Path $env:TEMP "alphacloudsync_job_${PID}_$($script:JobSeq).log"
        $weight = if ([double]$f.LocalBytes -gt 0) { [double]$f.LocalBytes } else { 104857600.0 }
        $expectedListed = if ($f.PSObject.Properties["LastListedCount"] -and [int]$f.LastListedCount -gt 0) { [int]$f.LastListedCount } else { 0 }
        $locArg = Format-WinArg $f.LocalPath
        $remArg = Format-WinArg "${targetRem}:$effRemote"
        $logArg = Format-WinArg $jobLog

        if ($Mode -eq "Restore") {
            if (-not (Test-Path -LiteralPath $f.LocalPath)) { New-Item -ItemType Directory -Path $f.LocalPath -Force | Out-Null }
            $localBak = Join-Path $RestoreBkDir "$(Get-SanitizedName $f.Name)\$dateStamp"
            New-Item -ItemType Directory -Path $localBak -Force | Out-Null
            $args = "copy $remArg $locArg --backup-dir $(Format-WinArg $localBak) $spdFlags $resilient --stats 1s -v --log-file $logArg $exFlag"
            $queuedJobs += [PSCustomObject]@{ Remote = $targetRem; Title = (L "jobTitleRestore"); FolderName = $f.Name; LocalPath = $f.LocalPath; TargetMode = $f.TargetMode; RemotePath = $effRemote; Arguments = $args; LogFile = $jobLog; FilesFromFile = $null; Weight = $weight; ExpectedListed = $expectedListed }
        } elseif ($Mode -eq "RestorePreview") {
            $args = "copy $remArg $locArg --dry-run $spdFlags $resilient --stats 1s -v --log-file $logArg $exFlag"
            $queuedJobs += [PSCustomObject]@{ Remote = $targetRem; Title = (L "jobTitleRestorePreview"); FolderName = $f.Name; LocalPath = $f.LocalPath; TargetMode = $f.TargetMode; RemotePath = $effRemote; Arguments = $args; LogFile = $jobLog; FilesFromFile = $null; Weight = $weight; ExpectedListed = $expectedListed }
        } else {
            if (-not (Test-Path -LiteralPath $f.LocalPath)) { Write-StudioLog -Msg "[GUARD] Skipped missing local folder: $($f.LocalPath)" -TargetRemote $targetRem; continue }
            $dryFlag = if ($Mode -eq "DryRun") { "--dry-run" } else { "" }
            $polName = switch ($cfg.DeletePolicy) { "Copy-Only" { L "deletePolicyCopyOnly" } "Strict Mirror" { L "deletePolicyStrictMirror" } default { L "deletePolicySafeArchive" } }
            $titleTag = if ($Mode -eq "DryRun") { L "jobTitleDryRun" } else { LF "jobTitleSync" @($polName) }

            # Fast targeted single/multi-file auto-upload (~2s! Runs BEFORE full-tree scan and filters locally so rclone --files-from never collides with --exclude-from!)
            $hasSpecialTargetPrefix = ($null -ne $TargetFiles) -and (@($TargetFiles | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and ($_.TrimStart().StartsWith("#") -or $_.TrimStart().StartsWith(";")) }).Count -gt 0)
            $canUseFilesFrom = ($Mode -eq "Sync" -and $null -ne $TargetFiles -and $TargetFiles.Count -gt 0 -and -not [bool]$exInfo.HasComplexPatterns -and -not $hasSpecialTargetPrefix)
            if ($canUseFilesFrom) {
                $exLinesArr = if ($exInfo.Enabled -and $exInfo.PSObject.Properties["Lines"]) { @($exInfo.Lines) } else { @() }
                $existingRel = @($TargetFiles | Where-Object {
                    -not [string]::IsNullOrWhiteSpace($_) -and
                    -not (Test-RelPathExcludedByRules -RelPath $_ -ExcludeLines $exLinesArr -ExcludeDesktopIni ([bool]$cfg.ShowFolderBadges)) -and
                    (Test-Path -LiteralPath (Join-Path $f.LocalPath ($_ -replace '/', '\')) -PathType Leaf)
                })
                if ($existingRel.Count -gt 0) {
                    Write-StudioLog -Msg "[AUTO-SYNC] Fast-uploading $($existingRel.Count) changed file(s) in '$($f.Name)'..." -TargetRemote $targetRem
                    $filesFromPath = Join-Path $env:TEMP "alphacloudsync_files_${PID}_$($script:JobSeq).txt"
                    [System.IO.File]::WriteAllLines($filesFromPath, $existingRel, (New-Object System.Text.UTF8Encoding($false)))
                    # Note: rclone strictly forbids mixing --files-from with --exclude-from/--exclude; exclusions were already applied locally above!
                    $args = "copy $locArg $remArg --files-from $(Format-WinArg $filesFromPath) $spdFlags $resilient --stats 1s -v --log-file $logArg"
                    $queuedJobs += [PSCustomObject]@{ Remote = $targetRem; Title = $titleTag; FolderName = $f.Name; LocalPath = $f.LocalPath; TargetMode = $f.TargetMode; RemotePath = $effRemote; Arguments = $args; LogFile = $jobLog; FilesFromFile = $filesFromPath; TargetFiles = $existingRel; Weight = $weight }
                }
                continue
            }

            $sourceCheck = Test-RcloneSourceHasIncludedFiles -LocalPath $f.LocalPath -ExcludeFlags $exFlag
            if (-not $sourceCheck.Safe) {
                $hadPreCheckError = $true
                Write-StudioLog -Msg "[ERR] Source safety check failed for '$($f.Name)': $($sourceCheck.Error)" -TargetRemote $targetRem
                Show-TrayToast -Title (L "toastSyncErrTitle" "AlphaCloudSync Sync Warning") -Body (LF "errGeneralBody" @($f.Name)) -Category "Error" -Icon ([System.Windows.Forms.ToolTipIcon]::Warning)
                continue
            }
            if (-not $sourceCheck.HasFiles) { Write-StudioLog -Msg "[GUARD] No files remain after exclusion rules for '$($f.Name)'; remote data was left untouched." -TargetRemote $targetRem; continue }

            $maxDelFlag = Get-MaxDeleteFlagString -Policy $cfg.DeletePolicy -Limit ([int]$cfg.MaxDeleteLimit)
            if ($cfg.DeletePolicy -eq "Copy-Only") {
                $args = "copy $locArg $remArg $spdFlags $resilient $dryFlag --stats 1s -v --log-file $logArg $exFlag"
            } elseif ($cfg.DeletePolicy -eq "Strict Mirror") {
                $args = "sync $locArg $remArg --drive-use-trash=true $maxDelFlag $spdFlags $resilient $dryFlag --stats 1s -v --log-file $logArg $exFlag"
            } else {
                $trash = "${targetRem}:_CloudSync_Trash_Archive/$dateStamp/$effRemote"
                $args = "sync $locArg $remArg --backup-dir $(Format-WinArg $trash) --drive-use-trash=true $spdFlags $resilient $dryFlag --stats 1s -v --log-file $logArg $exFlag"
            }
            $queuedJobs += [PSCustomObject]@{ Remote = $targetRem; Title = $titleTag; FolderName = $f.Name; LocalPath = $f.LocalPath; TargetMode = $f.TargetMode; RemotePath = $effRemote; Arguments = $args; LogFile = $jobLog; FilesFromFile = $null; Weight = $weight; ExpectedListed = $expectedListed }
        }
    }

    if ($queuedJobs.Count -eq 0) { return }

    $rt = Get-AccountRuntime -TargetRemote $targetRem
    if ($rt.PSObject.Properties["RecentlyCompleted"] -and $null -ne $rt.RecentlyCompleted) { $rt.RecentlyCompleted.Clear() }
    $script:LastBatchMode = $Mode; $script:LastBatchOnlyFolder = $OnlyFolderPath; $script:LastBatchIsAuto = [bool]$IsAutoSync; $script:BatchHadError = $hadPreCheckError; $script:WasPausedByUser = $false
    $script:UploadedCount = 0; $rt.UploadedCount = 0; $rt.ArchivedCount = 0; $rt.PreviewCount = 0; $rt.WasPausedByUser = $false; $rt.LastOverallPct = 0.0
    $script:JobQueue.Clear()
    if (-not $PreserveFeed -and $Mode -eq "DryRun") {
        # Clear only old Preview/Queued rows (Priority 2) before fresh Preview; keep Completed history (Priority 1) intact
        for ($i = $rt.ActivityItems.Count - 1; $i -ge 0; $i--) {
            $pri = if ($rt.ActivityItems[$i].PSObject.Properties["Priority"]) { [int]$rt.ActivityItems[$i].Priority } else { 1 }
            if ($pri -eq 2) { $rt.ActivityItems.RemoveAt($i) }
        }
    }
    if ($Mode -eq "Restore" -and $null -ne $script:WatchHub) { $script:WatchHub.Paused = $true }

    $script:SyncingRemote = $targetRem
    $script:BatchTotalFolders = $queuedJobs.Count; $script:BatchCurrentIndex = 0; $script:BatchCompletedWeight = 0.0
    $script:BatchTotalWeight  = ($queuedJobs | Measure-Object -Property Weight -Sum).Sum
    if ($script:BatchTotalWeight -le 0) { $script:BatchTotalWeight = [double]$queuedJobs.Count }
    foreach ($qj in $queuedJobs) { $script:JobQueue.Enqueue($qj) }
    Start-NextStudioJob
}

function Add-LocalFolderToList {
    param([string]$SelPath)
    if ([string]::IsNullOrWhiteSpace($SelPath) -or -not (Test-Path -LiteralPath $SelPath -PathType Container)) { return }
    $leaf = Split-Path -Path $SelPath -Leaf
    if ([string]::IsNullOrWhiteSpace($leaf)) { $leaf = ($SelPath.TrimEnd('\', ':') + "_Drive") }
    $cfg = Get-Settings
    $compLabel = if ([string]::IsNullOrWhiteSpace($cfg.ComputerLabel)) { "My Computer" } else { $cfg.ComputerLabel.Trim() }
    $modeAns = Show-AlphaMessageBox -Message (LF "msgTargetModeBody" @($leaf, $compLabel)) -Title (L "msgTargetModeTitle") -Buttons "YesNoCancel" -Icon "Question"
    if ($modeAns -eq [System.Windows.MessageBoxResult]::Cancel) { return }
    $tMode = if ($modeAns -eq [System.Windows.MessageBoxResult]::No) { "My Computer" } else { "My Drive" }

    Persist-GridCheckboxChanges
    $folders = @(Get-SyncFolders -TargetRemote $script:ActiveRemote)
    if ($folders | Where-Object { $_.LocalPath -ieq $SelPath }) { Write-StudioLog "[!] Folder already in list: $SelPath"; return }
    # Prevent cloud remote collision when two different local paths share the same leaf folder name
    $uniqueName = $leaf
    $parentDir = Split-Path -Path $SelPath -Parent
    $parentLeaf = if (-not [string]::IsNullOrWhiteSpace($parentDir)) { Split-Path -Path $parentDir -Leaf } else { "" }
    $existingNames = @($folders | ForEach-Object { $_.RemotePath.Trim('/').ToLowerInvariant() })
    if ($existingNames -contains $uniqueName.ToLowerInvariant()) {
        if (-not [string]::IsNullOrWhiteSpace($parentLeaf) -and ($existingNames -notcontains "$leaf ($parentLeaf)".ToLowerInvariant())) {
            $uniqueName = "$leaf ($parentLeaf)"
        } else {
            $n = 2
            while ($existingNames -contains "$leaf-$n".ToLowerInvariant()) { $n++ }
            $uniqueName = "$leaf-$n"
        }
    }
    $folders += [PSCustomObject]@{
        Enabled = $true; Name = $uniqueName; LocalPath = $SelPath; TargetMode = $tMode; RemotePath = $uniqueName
        LocalSize = "Click 'Scan'"; LocalBytes = 0.0; RemoteSize = "Click 'Scan'"; LastStatus = "Ready"
    }
    Save-SyncFolders -Folders $folders -TargetRemote $script:ActiveRemote
    if ([bool]$cfg.ShowFolderBadges) { $null = Set-SyncedFolderBadge -FolderPath $SelPath }
    Update-FoldersGrid
    Sync-RealTimeWatchers
    Write-StudioLog "[OK] Added folder '$uniqueName' (Target: $tMode)"
}

# ==============================================================================
# EVENT HANDLERS (STABLE TAG-BASED LOGIC + MULTI-ACCOUNT DRIVES HUB)
# ==============================================================================
function Test-EventFromInputControl {
    param($Source)
    $cur = $Source
    while ($null -ne $cur) {
        if ($cur -is [System.Windows.Controls.ComboBox] -or $cur -is [System.Windows.Controls.ComboBoxItem] -or $cur -is [System.Windows.Controls.CheckBox]) { return $true }
        try {
            if ($cur -is [System.Windows.Media.Visual] -or $cur -is [System.Windows.Media.Media3D.Visual3D]) { $cur = [System.Windows.Media.VisualTreeHelper]::GetParent($cur) }
            else { $cur = [System.Windows.LogicalTreeHelper]::GetParent($cur) }
        } catch { break }
    }
    return $false
}

function Switch-ActiveAccountRemote {
    param([string]$TargetRemote)
    if ([string]::IsNullOrWhiteSpace($TargetRemote) -or $TargetRemote -eq $script:ActiveRemote) { return }
    Persist-GridCheckboxChanges
    $script:ActiveRemote = $TargetRemote
    $cfg = Get-Settings; $cfg.ActiveRemote = $TargetRemote; Save-Settings -Obj $cfg
    Refresh-ProfilesDropdown
    Refresh-SidebarAccountsOverview
    Refresh-SettingsAccountsList
    Refresh-StudioHeader
    Sync-RealTimeWatchers
    if (Get-Command Promote-AccountInHydrationQueue -ErrorAction SilentlyContinue) {
        Promote-AccountInHydrationQueue -TargetRemote $TargetRemote
    }
}

function Invoke-DisconnectAccountRemote {
    param([string]$TargetRemote)
    if ([string]::IsNullOrWhiteSpace($TargetRemote)) { return }
    $disp = Get-AccountDisplayLabel -TargetRemote $TargetRemote
    $ans = Show-AlphaMessageBox -Message (LF "msgConfirmSignOutBody" @($disp)) -Title (L "msgConfirmSignOutTitle") -Buttons "YesNo" -Icon "Question"
    if ($ans -eq [System.Windows.MessageBoxResult]::Yes) {
        $signedOutRem = $TargetRemote
        if ($script:IsSyncRunning -and $script:SyncingRemote -eq $signedOutRem) {
            Invoke-PauseOrStopSync
        }
        $uInfo = Get-UnifiedMountInfo
        $wasInUni = ($null -ne $uInfo -and ($uInfo.Remotes.Count -eq 0 -or ($uInfo.Remotes -contains $signedOutRem)))
        # Archive full per-account profile (folders + JSON exclusion rules + preferences) by Google email before sign-out
        Save-AccountEmailSnapshot -TargetRemote $signedOutRem
        Invoke-ToggleMount -TargetRemote $signedOutRem -ForceUnmount
        $null = Invoke-RcloneCapture -Arguments "config delete $(Format-WinArg $signedOutRem) --quiet"
        Clear-RcloneConfigDumpCache
        $script:CachedDriveRemotes = @()
        if ($script:IdentityCache.ContainsKey($signedOutRem))  { $script:IdentityCache.Remove($signedOutRem) }
        if ($script:LastAboutCache.ContainsKey($signedOutRem)) { $script:LastAboutCache.Remove($signedOutRem) }
        Save-UiAccountCache
        $pMap = Get-AccountPrefsMap
        if ($pMap.ContainsKey($signedOutRem)) { $pMap.Remove($signedOutRem); Save-AccountPrefsMap -Map $pMap }
        if ($wasInUni) { Invoke-RefreshActiveUnifiedPool -QuietExplorer }
        $remLeft = @(Get-ConfiguredDriveRemotes -ForceRefresh)
        $script:CachedDriveRemotes = $remLeft
        if ($script:ActiveRemote -eq $signedOutRem) {
            $script:ActiveRemote = if ($remLeft.Count -gt 0) { $remLeft[0] } else { "gdrive" }
            $cfg = Get-Settings; $cfg.ActiveRemote = $script:ActiveRemote; Save-Settings -Obj $cfg
        }
        Refresh-ProfilesDropdown -ForceRefresh
        Refresh-SidebarAccountsOverview -ForceRefresh
        Refresh-SettingsAccountsList -ForceRefresh
        Refresh-StudioHeader -ForceRefresh
        Sync-RealTimeWatchers
    }
}

$ListSidebarAccounts.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, [System.Windows.RoutedEventHandler]{
    param($s, $e)
    try {
        $btn = $e.OriginalSource
        while ($null -ne $btn -and $btn -isnot [System.Windows.Controls.Button]) {
            if ($btn -is [System.Windows.Media.Visual] -or $btn -is [System.Windows.Media.Media3D.Visual3D]) { $btn = [System.Windows.Media.VisualTreeHelper]::GetParent($btn) }
            else { $btn = [System.Windows.LogicalTreeHelper]::GetParent($btn) }
        }
        if ($null -ne $btn -and $btn.Uid -eq "SidebarAccountCard" -and $btn.Tag) {
            Switch-ActiveAccountRemote -TargetRemote $btn.Tag.ToString()
        }
    } catch {}
})

if ($null -ne $ListSettingsAccounts) {
    $ListSettingsAccounts.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, [System.Windows.RoutedEventHandler]{
        param($s, $e)
        try {
            $btn = $e.OriginalSource
            while ($null -ne $btn -and $btn -isnot [System.Windows.Controls.Button]) {
                if ($btn -is [System.Windows.Media.Visual] -or $btn -is [System.Windows.Media.Media3D.Visual3D]) { $btn = [System.Windows.Media.VisualTreeHelper]::GetParent($btn) }
                else { $btn = [System.Windows.LogicalTreeHelper]::GetParent($btn) }
            }
            if ($null -eq $btn -or $null -eq $btn.Tag) { return }
            $rem = $btn.Tag.ToString()
            switch ($btn.Uid) {
                "BtnReconnectAccount" {
                    $authOk = Invoke-GDriveAuth -TargetRemote $rem
                    Clear-RcloneConfigDumpCache
                    if ($authOk) {
                        if ($script:AuthExpiredRemotes.ContainsKey($rem)) { $script:AuthExpiredRemotes.Remove($rem) }
                        $script:AuthVerifiedRemotes[$rem] = $true
                        $null = Get-ConnectedGoogleIdentity -TargetRemote $rem
                        Save-UiAccountCache
                        Apply-HydratedAccountToUi -TargetRemote $rem
                        Refresh-SidebarAccountsOverview -ForceRefresh
                        Refresh-SettingsAccountsList -ForceRefresh
                        if ($rem -eq $script:ActiveRemote) { Refresh-StudioHeader -ForceRefresh }
                        if (Get-Command Promote-AccountInHydrationQueue -ErrorAction SilentlyContinue) {
                            Promote-AccountInHydrationQueue -TargetRemote $rem
                        }
                    }
                }
                "BtnSetDefaultAccount" {
                    Switch-ActiveAccountRemote -TargetRemote $rem
                }
                "BtnOpenWebAccount" {
                    try { [System.Diagnostics.Process]::Start((New-Object System.Diagnostics.ProcessStartInfo("https://drive.google.com/") -Property @{ UseShellExecute = $true })) } catch {}
                }
                "BtnSignOutAccount" {
                    Invoke-DisconnectAccountRemote -TargetRemote $rem
                }
            }
        } catch {}
    })
}

$CmbLanguage.Add_SelectionChanged({
    if ($script:IsRefreshing) { return }
    try {
        if ($null -ne $CmbLanguage.SelectedItem -and $CmbLanguage.SelectedItem.Tag) {
            Apply-UiLanguage -Lang $CmbLanguage.SelectedItem.Tag.ToString()
            Refresh-StudioHeader
        }
    } catch {}
})

function Invoke-RefreshActiveUnifiedPool {
    param([switch]$ForceShow, [switch]$QuietExplorer)
    $pool = @(Get-UnifiedPoolRemotes)
    $uInfo = Get-UnifiedMountInfo
    if ($pool.Count -eq 0) {
        if ($null -ne $uInfo) { Invoke-ToggleUnifiedMount -ForceUnmount }
        return
    }
    if ($ForceShow -or $null -ne $uInfo) {
        $targetLtr = if ($null -ne $uInfo -and -not [string]::IsNullOrWhiteSpace($uInfo.Letter)) { $uInfo.Letter } else { Get-AutoUnifiedDriveLetter }
        Write-StudioLog "Updating Unified Drive ($targetLtr) with $($pool.Count) account(s)..."
        Invoke-UiPump
        Invoke-ToggleUnifiedMount -Letter $targetLtr -TargetRemotes $pool -ForceMount -QuietExplorer:$QuietExplorer
    }
}

function Invoke-HideSingleAccountDrive {
    param([string]$TargetRemote)
    if ([string]::IsNullOrWhiteSpace($TargetRemote)) { return }
    $disp = Get-AccountDisplayLabel -TargetRemote $TargetRemote
    $uInfo = Get-UnifiedMountInfo
    $wasInUni = ($null -ne $uInfo -and ($uInfo.Remotes.Count -eq 0 -or ($uInfo.Remotes -contains $TargetRemote)))
    $activeSep = Get-MountedLetterForRemote -TargetRemote $TargetRemote
    Set-AccountPref -Remote $TargetRemote -DriveAssignment "Hidden"
    if ($null -ne $activeSep) {
        Write-StudioLog -Msg "Hiding drive ($activeSep) for '$disp'..." -TargetRemote $TargetRemote
        Invoke-UiPump
        Invoke-ToggleMount -TargetRemote $TargetRemote -ForceUnmount
    } elseif ($wasInUni) {
        Write-StudioLog -Msg "Excluding '$disp' from Unified Drive while keeping other accounts active..." -TargetRemote $TargetRemote
        Invoke-UiPump
        Invoke-RefreshActiveUnifiedPool -QuietExplorer
    }
}

function Invoke-ShowSingleAccountDrive {
    param(
        [string]$TargetRemote,
        [ValidateSet("Auto", "Unified", "Separate")][string]$Mode = "Auto",
        [string]$Letter = "",
        [switch]$QuietExplorer
    )
    if ([string]::IsNullOrWhiteSpace($TargetRemote)) { return }
    if (-not (Test-GDriveConfigured -TargetRemote $TargetRemote)) {
        $okAuth = Invoke-GDriveAuth -TargetRemote $TargetRemote
        if (-not $okAuth) { return }
    }
    $disp = Get-AccountDisplayLabel -TargetRemote $TargetRemote
    $effMode = $Mode
    if ($effMode -eq "Auto") {
        $cfg = Get-Settings
        $uInfoCheck = Get-UnifiedMountInfo
        $effMode = if ($cfg.DriveLayout -eq "Unified" -or $null -ne $uInfoCheck) { "Unified" } else { "Separate" }
    }
    if ($effMode -eq "Unified") {
        Set-AccountPref -Remote $TargetRemote -DriveAssignment "Unified"
        $activeSep = Get-MountedLetterForRemote -TargetRemote $TargetRemote
        if ($null -ne $activeSep) { Invoke-ToggleMount -TargetRemote $TargetRemote -ForceUnmount -SilentToast }
        Write-StudioLog -Msg "Showing '$disp' inside Unified Drive..." -TargetRemote $TargetRemote
        Invoke-UiPump
        Invoke-RefreshActiveUnifiedPool -ForceShow -QuietExplorer:$QuietExplorer
    } else {
        $uInfo = Get-UnifiedMountInfo
        $wasInUni = ($null -ne $uInfo -and ($uInfo.Remotes.Count -eq 0 -or ($uInfo.Remotes -contains $TargetRemote)))
        $prefLtr = if ($Letter -match '^[A-Z]:$') { $Letter.ToUpperInvariant() } else { Get-AccountPreferredDrive -TargetRemote $TargetRemote -DefaultLetter "" }
        $avail = @(Get-AvailableDriveLetters -TargetRemote $TargetRemote -Preferred $prefLtr)
        if ($avail.Count -eq 0) {
            Write-StudioLog -Msg "[WARN] No free Windows drive letters available for '$disp'." -TargetRemote $TargetRemote
            return
        }
        $ltrUse = if ($avail -contains $prefLtr) { $prefLtr } else { $avail[0] }
        Set-AccountPref -Remote $TargetRemote -DriveAssignment "Separate" -PreferredDrive $ltrUse
        if ($TargetRemote -eq $script:ActiveRemote) { $cfg = Get-Settings; $cfg.PreferredDrive = $ltrUse; Save-Settings -Obj $cfg }
        $activeSep = Get-MountedLetterForRemote -TargetRemote $TargetRemote
        if ($null -ne $activeSep -and $activeSep -ne $ltrUse) {
            Write-StudioLog -Msg "Moving '$disp' Windows drive from $activeSep to $ltrUse..." -TargetRemote $TargetRemote
            Invoke-UiPump
            Invoke-ToggleMount -TargetRemote $TargetRemote -ForceUnmount -SilentToast
            Invoke-ToggleMount -TargetRemote $TargetRemote -Letter $ltrUse -ForceMount -QuietExplorer:$QuietExplorer
        } elseif ($wasInUni) {
            Write-StudioLog -Msg "Moving '$disp' out of Unified Drive to standalone drive $ltrUse..." -TargetRemote $TargetRemote
            Invoke-UiPump
            Invoke-RefreshActiveUnifiedPool -QuietExplorer
            Invoke-ToggleMount -TargetRemote $TargetRemote -Letter $ltrUse -ForceMount -QuietExplorer:$QuietExplorer
        } elseif ($null -eq $activeSep) {
            Write-StudioLog -Msg "Mounting '$disp' on Windows drive $ltrUse..." -TargetRemote $TargetRemote
            Invoke-UiPump
            Invoke-ToggleMount -TargetRemote $TargetRemote -Letter $ltrUse -ForceMount -QuietExplorer:$QuietExplorer
        }
    }
}

function Invoke-ToggleSingleAccountDrive {
    param([string]$TargetRemote, [string]$PreferredLetter = "")
    if ([string]::IsNullOrWhiteSpace($TargetRemote)) { return }
    $assign = Get-AccountDriveAssignment -TargetRemote $TargetRemote
    $activeSep = Get-MountedLetterForRemote -TargetRemote $TargetRemote
    $uInfo = Get-UnifiedMountInfo
    $inUni = ($null -eq $activeSep -and $null -ne $uInfo -and (($uInfo.Remotes.Count -gt 0 -and ($uInfo.Remotes -contains $TargetRemote)) -or ($uInfo.Remotes.Count -eq 0 -and $assign -ne "Hidden")))
    if ($null -ne $activeSep -or $inUni) {
        Invoke-HideSingleAccountDrive -TargetRemote $TargetRemote
    } elseif ($assign -eq "Hidden") {
        Invoke-ShowSingleAccountDrive -TargetRemote $TargetRemote -Mode "Auto" -Letter $PreferredLetter -QuietExplorer
    } elseif ($assign -eq "Unified") {
        Invoke-ShowSingleAccountDrive -TargetRemote $TargetRemote -Mode "Unified" -QuietExplorer
    } else {
        Invoke-ShowSingleAccountDrive -TargetRemote $TargetRemote -Mode "Separate" -Letter $PreferredLetter -QuietExplorer
    }
}

$CmbMountMode.Add_SelectionChanged({
    if ($script:IsRefreshing) { return }
    try {
        if ($null -ne $CmbMountMode.SelectedItem -and $CmbMountMode.SelectedItem.Tag) {
            $tag = $CmbMountMode.SelectedItem.Tag.ToString()
            if ($tag -eq "Hidden") {
                Invoke-HideSingleAccountDrive -TargetRemote $script:ActiveRemote
                Refresh-StudioHeader
            } elseif ($tag -eq "Unified") {
                Invoke-ShowSingleAccountDrive -TargetRemote $script:ActiveRemote -Mode "Unified" -QuietExplorer
                Refresh-StudioHeader
            } else {
                $cfg = Get-Settings
                $prevMode = $cfg.MountMode
                $cfg.MountMode = $tag
                Save-Settings -Obj $cfg
                $curAssign = Get-AccountDriveAssignment -TargetRemote $script:ActiveRemote
                if ($curAssign -eq "Unified" -or $curAssign -eq "Hidden") {
                    Invoke-ShowSingleAccountDrive -TargetRemote $script:ActiveRemote -Mode "Separate" -QuietExplorer
                } elseif ($prevMode -ne $tag) {
                    $activeSep = Get-MountedLetterForRemote -TargetRemote $script:ActiveRemote
                    if ($null -ne $activeSep) {
                        Invoke-ToggleMount -TargetRemote $script:ActiveRemote -ForceUnmount -SilentToast
                        Invoke-ToggleMount -TargetRemote $script:ActiveRemote -Letter $activeSep -ForceMount -QuietExplorer
                    }
                }
                Refresh-StudioHeader
            }
        }
    } catch {}
})

$CmbMountScope.Add_SelectionChanged({
    if ($script:IsRefreshing) { return }
    try {
        if ($null -ne $CmbMountScope.SelectedItem -and $CmbMountScope.SelectedItem.Tag) {
            $newScope = $CmbMountScope.SelectedItem.Tag.ToString()
            $oldScope = Get-AccountMountScope -TargetRemote $script:ActiveRemote
            if ($newScope -eq $oldScope) { return }
            Set-AccountPref -Remote $script:ActiveRemote -MountScope $newScope
            $activeLtr = Get-MountedLetterForRemote -TargetRemote $script:ActiveRemote
            if ($null -ne $activeLtr) {
                $disp = Get-AccountDisplayLabel -TargetRemote $script:ActiveRemote
                Write-StudioLog "Remounting '$disp' on $activeLtr with view scope '$newScope'..."
                Invoke-UiPump
                Invoke-ToggleMount -TargetRemote $script:ActiveRemote -ForceUnmount
                Invoke-ToggleMount -TargetRemote $script:ActiveRemote -Letter $activeLtr -ForceMount -QuietExplorer
            } else {
                $uInfo = Get-UnifiedMountInfo
                if ($null -ne $uInfo -and ($uInfo.Remotes.Count -eq 0 -or ($uInfo.Remotes -contains $script:ActiveRemote))) {
                    Invoke-RefreshActiveUnifiedPool -QuietExplorer
                }
            }
            Refresh-StudioHeader
        }
    } catch {}
})

$ChkStartup.Add_Click({ try { Set-StartupEnabled -Enable ([bool]$ChkStartup.IsChecked) } catch {} })

$CmbAccountProfile.Add_SelectionChanged({
    if ($script:IsRefreshing) { return }
    try {
        if ($null -ne $CmbAccountProfile.SelectedItem) {
            $selRemote = if ($CmbAccountProfile.SelectedItem.PSObject.Properties["Tag"] -and $CmbAccountProfile.SelectedItem.Tag) { $CmbAccountProfile.SelectedItem.Tag.ToString() } else { $CmbAccountProfile.SelectedItem.ToString() }
            Switch-ActiveAccountRemote -TargetRemote $selRemote
        }
    } catch {}
})

$CmbDriveLetter.Add_SelectionChanged({
    if ($script:IsRefreshing) { return }
    try {
        if ($null -ne $CmbDriveLetter.SelectedItem) {
            $selVal = Get-SelectedDriveLetter
            if ($selVal -eq "__HIDDEN__") {
                Invoke-HideSingleAccountDrive -TargetRemote $script:ActiveRemote
                Refresh-StudioHeader
            } elseif ($selVal -eq "__UNIFIED__") {
                Invoke-ShowSingleAccountDrive -TargetRemote $script:ActiveRemote -Mode "Unified" -QuietExplorer
                Refresh-StudioHeader
            } else {
                Invoke-ShowSingleAccountDrive -TargetRemote $script:ActiveRemote -Mode "Separate" -Letter $selVal -QuietExplorer
                Refresh-StudioHeader
            }
        }
    } catch {}
})

$CmbDeletePolicy.Add_SelectionChanged({
    if ($script:IsRefreshing) { return }
    try {
        if ($null -ne $CmbDeletePolicy.SelectedItem -and $CmbDeletePolicy.SelectedItem.Tag) {
            $pol = $CmbDeletePolicy.SelectedItem.Tag.ToString()
            $cfg = Get-Settings; $cfg.DeletePolicy = $pol; Save-Settings -Obj $cfg
            Update-DeletePolicyHint -Policy $pol
        }
    } catch {}
})

$CmbDefaultTarget.Add_SelectionChanged({
    if ($script:IsRefreshing) { return }
    try {
        if ($null -ne $CmbDefaultTarget.SelectedItem -and $CmbDefaultTarget.SelectedItem.Tag) {
            $newT = $CmbDefaultTarget.SelectedItem.Tag.ToString()
            Set-AccountPref -Remote $script:ActiveRemote -DefaultTargetMode $newT
            $fList = @(Get-SyncFolders -TargetRemote $script:ActiveRemote)
            if ($fList.Count -gt 0) {
                foreach ($f in $fList) { $f.TargetMode = $newT }
                Save-SyncFolders -Folders $fList -TargetRemote $script:ActiveRemote
            }
            $disp = Get-AccountDisplayLabel -TargetRemote $script:ActiveRemote
            Write-StudioLog "[OK] Updated backup destination for '$disp' to '$newT'."
            Refresh-StudioHeader
        }
    } catch {}
})

$CmbSpeedPreset.Add_SelectionChanged({
    if ($script:IsRefreshing) { return }
    try {
        if ($null -ne $CmbSpeedPreset.SelectedItem -and $CmbSpeedPreset.SelectedItem.Tag) {
            $cfg = Get-Settings; $cfg.SpeedPreset = $CmbSpeedPreset.SelectedItem.Tag.ToString(); Save-Settings -Obj $cfg
        }
    } catch {}
})

$CmbMaxDelete.Add_SelectionChanged({
    if ($script:IsRefreshing) { return }
    try {
        if ($null -ne $CmbMaxDelete.SelectedItem -and $null -ne $CmbMaxDelete.SelectedItem.Tag) {
            $limVal = 0
            [void][int]::TryParse($CmbMaxDelete.SelectedItem.Tag.ToString(), [ref]$limVal)
            $cfg = Get-Settings; $cfg.MaxDeleteLimit = [math]::Max(0, $limVal); Save-Settings -Obj $cfg
        }
    } catch {}
})

$TxtComputerLabel.Add_LostFocus({
    try {
        $cfg = Get-Settings
        $cfg.ComputerLabel = if ([string]::IsNullOrWhiteSpace($TxtComputerLabel.Text)) { "My Computer" } else { $TxtComputerLabel.Text.Trim() }
        Save-Settings -Obj $cfg; Update-FoldersGrid
    } catch {}
})

if ($null -ne $BtnAuthToggle) {
    $BtnAuthToggle.Add_Click({
        try {
            if ($script:IsSignedIn) {
                Invoke-DisconnectAccountRemote -TargetRemote $script:ActiveRemote
            } else {
                Invoke-UiPump
                $null = Invoke-GDriveAuth -TargetRemote $script:ActiveRemote
                Clear-RcloneConfigDumpCache
                $script:CachedDriveRemotes = @()
                $null = @(Get-ConfiguredDriveRemotes -ForceRefresh)
                Refresh-ProfilesDropdown -ForceRefresh
                Refresh-SidebarAccountsOverview -ForceRefresh
                Refresh-SettingsAccountsList -ForceRefresh
                Refresh-StudioHeader -ForceRefresh
            }
        } catch { Write-StudioLog "[ERR] Auth error: $($_.Exception.Message)" }
    })
}

function Apply-DriveLayoutChange {
    param([string]$NewLayout)
    if ($NewLayout -notin @("Separate", "Unified")) { return }
    $cfg = Get-Settings
    if ($cfg.DriveLayout -eq $NewLayout) { return }
    $cfg.DriveLayout = $NewLayout
    Save-Settings -Obj $cfg

    $hadUnified = ($null -ne (Get-UnifiedMountLetter))
    $hadSeparate = $false
    $remotes = @(Get-ConfiguredDriveRemotes)
    $activeRemotes = @()
    foreach ($rem in $remotes) {
        $curA = Get-AccountDriveAssignment -TargetRemote $rem
        if ($curA -ne "Hidden") {
            Set-AccountPref -Remote $rem -DriveAssignment $NewLayout
            $activeRemotes += $rem
        }
        if ($null -ne (Get-MountedLetterForRemote -TargetRemote $rem)) { $hadSeparate = $true }
    }
    if ($hadUnified -or $hadSeparate) {
        Invoke-ToggleUnifiedMount -ForceUnmount
        foreach ($rem in $remotes) {
            if ($null -ne (Get-MountedLetterForRemote -TargetRemote $rem)) { Invoke-ToggleMount -TargetRemote $rem -ForceUnmount }
        }
        if ($NewLayout -eq "Unified" -and $activeRemotes.Count -gt 0) {
            $autoU = Get-AutoUnifiedDriveLetter
            Write-StudioLog "Switching to Unified Single Drive ($autoU) for $($activeRemotes.Count) active account(s)..."
            Invoke-UiPump
            Invoke-ToggleUnifiedMount -Letter $autoU -TargetRemotes $activeRemotes -ForceMount -QuietExplorer
        } elseif ($NewLayout -eq "Separate") {
            $reservedInBatch = @()
            foreach ($rem in $activeRemotes) {
                $prefLtr = Get-AccountPreferredDrive -TargetRemote $rem -DefaultLetter ""
                $avail = @(Get-AvailableDriveLetters -TargetRemote $rem -Preferred $prefLtr -ReservedLetters $reservedInBatch)
                if ($avail.Count -gt 0) {
                    $pickLetter = $avail[0]
                    $reservedInBatch += $pickLetter
                    Invoke-UiPump
                    Invoke-ToggleMount -TargetRemote $rem -Letter $pickLetter -ForceMount -QuietExplorer
                }
            }
        }
    }
    Refresh-StudioHeader
}

$CmbDriveLayout.Add_SelectionChanged({
    if ($script:IsRefreshing) { return }
    try {
        if ($null -ne $CmbDriveLayout.SelectedItem -and $CmbDriveLayout.SelectedItem.Tag) {
            Apply-DriveLayoutChange -NewLayout $CmbDriveLayout.SelectedItem.Tag.ToString()
        }
    } catch {}
})

$CmbDriveLayoutSettings.Add_SelectionChanged({
    if ($script:IsRefreshing) { return }
    try {
        if ($null -ne $CmbDriveLayoutSettings.SelectedItem -and $CmbDriveLayoutSettings.SelectedItem.Tag) {
            Apply-DriveLayoutChange -NewLayout $CmbDriveLayoutSettings.SelectedItem.Tag.ToString()
        }
    } catch {}
})

# Multi-Account Simultaneous Explorer Mount / Unmount All + Hybrid Unified Pool!
$BtnMountAll.Add_Click({
    try {
        $cfg = Get-Settings
        $remotes = @(Get-ConfiguredDriveRemotes)
        $visibleRemotes = @($remotes | Where-Object { (Get-AccountDriveAssignment -TargetRemote $_) -ne "Hidden" })
        if ($visibleRemotes.Count -eq 0 -and $remotes.Count -gt 0) {
            $defAssign = if ($cfg.DriveLayout -eq "Unified") { "Unified" } else { "Separate" }
            foreach ($r in $remotes) { Set-AccountPref -Remote $r -DriveAssignment $defAssign }
            $visibleRemotes = $remotes
        }
        $pool = @(Get-UnifiedPoolRemotes)
        $reservedInBatch = @()
        if ($pool.Count -gt 0) {
            $autoU = Get-AutoUnifiedDriveLetter
            Write-StudioLog "Mounting Unified Single Drive ($autoU) with $($pool.Count) account(s)..."
            Invoke-UiPump
            Invoke-ToggleUnifiedMount -Letter $autoU -TargetRemotes $pool -ForceMount
            $reservedInBatch += $autoU
        } else {
            Invoke-ToggleUnifiedMount -ForceUnmount
        }
        foreach ($rem in ($visibleRemotes | Where-Object { $pool -notcontains $_ })) {
            $already = Get-MountedLetterForRemote -TargetRemote $rem
            if ($null -eq $already) {
                $prefLtr = Get-AccountPreferredDrive -TargetRemote $rem -DefaultLetter ""
                $avail = @(Get-AvailableDriveLetters -TargetRemote $rem -Preferred $prefLtr -ReservedLetters $reservedInBatch)
                if ($avail.Count -gt 0) {
                    $pickLetter = $avail[0]
                    $reservedInBatch += $pickLetter
                    $disp = Get-AccountDisplayLabel -TargetRemote $rem
                    Write-StudioLog "Mounting account '$disp' to Windows drive $pickLetter..."
                    Invoke-UiPump
                    Invoke-ToggleMount -TargetRemote $rem -Letter $pickLetter -ForceMount -QuietExplorer
                } else {
                    Write-StudioLog "[WARN] No free Windows drive letters left to mount '$rem'."
                }
            }
        }
        Refresh-StudioHeader
    } catch { Write-StudioLog "[ERR] $($_.Exception.Message)" }
})

$BtnUnmountAll.Add_Click({
    try {
        Invoke-ToggleUnifiedMount -ForceUnmount
        foreach ($rem in @(Get-ConfiguredDriveRemotes)) {
            $already = Get-MountedLetterForRemote -TargetRemote $rem
            if ($null -ne $already) { Invoke-ToggleMount -TargetRemote $rem -ForceUnmount }
        }
        Refresh-StudioHeader
    } catch { Write-StudioLog "[ERR] $($_.Exception.Message)" }
})

$BtnToggleDriveRow.Add_Click({
    try {
        $sel = $GridMultiDrives.SelectedItem
        $targetRem = if ($null -ne $sel -and -not [string]::IsNullOrWhiteSpace($sel.Remote)) { $sel.Remote } else { $script:ActiveRemote }
        $pickLtr = if ($null -ne $sel -and -not [string]::IsNullOrWhiteSpace($sel.SelectedLetter) -and $sel.SelectedLetter -match '^[A-Z]:$') { $sel.SelectedLetter } else { "" }
        Invoke-ToggleSingleAccountDrive -TargetRemote $targetRem -PreferredLetter $pickLtr
        Refresh-StudioHeader
    } catch { Write-StudioLog "[ERR] $($_.Exception.Message)" }
})

# Auto-select DataGridRow on right-click so CtxMenuDrives always targets the clicked account!
$GridMultiDrives.Add_PreviewMouseRightButtonDown({
    param($s, $e)
    try {
        $cur = $e.OriginalSource
        while ($null -ne $cur -and $cur -isnot [System.Windows.Controls.DataGridRow]) {
            if ($cur -is [System.Windows.Media.Visual] -or $cur -is [System.Windows.Media.Media3D.Visual3D]) { $cur = [System.Windows.Media.VisualTreeHelper]::GetParent($cur) }
            else { $cur = [System.Windows.LogicalTreeHelper]::GetParent($cur) }
        }
        if ($null -ne $cur) { $GridMultiDrives.SelectedItem = $cur.Item }
    } catch {}
})

if ($null -ne $CtxDriveToggle) {
    $CtxDriveToggle.Add_Click({
        try {
            $sel = $GridMultiDrives.SelectedItem
            if ($null -eq $sel -or [string]::IsNullOrWhiteSpace($sel.Remote)) { return }
            $pickLtr = if ($sel.SelectedLetter -match '^[A-Z]:$') { $sel.SelectedLetter } else { "" }
            Invoke-ToggleSingleAccountDrive -TargetRemote $sel.Remote -PreferredLetter $pickLtr
            Refresh-StudioHeader
        } catch {}
    })
}
if ($null -ne $CtxDriveUnified) {
    $CtxDriveUnified.Add_Click({
        try {
            $sel = $GridMultiDrives.SelectedItem
            if ($null -eq $sel -or [string]::IsNullOrWhiteSpace($sel.Remote)) { return }
            Invoke-ShowSingleAccountDrive -TargetRemote $sel.Remote -Mode "Unified" -QuietExplorer
            Refresh-StudioHeader
        } catch {}
    })
}
if ($null -ne $CtxDriveSeparate) {
    $CtxDriveSeparate.Add_Click({
        try {
            $sel = $GridMultiDrives.SelectedItem
            if ($null -eq $sel -or [string]::IsNullOrWhiteSpace($sel.Remote)) { return }
            $pickLtr = if ($sel.SelectedLetter -match '^[A-Z]:$') { $sel.SelectedLetter } else { "" }
            Invoke-ShowSingleAccountDrive -TargetRemote $sel.Remote -Mode "Separate" -Letter $pickLtr -QuietExplorer
            Refresh-StudioHeader
        } catch {}
    })
}
if ($null -ne $CtxDriveHide) {
    $CtxDriveHide.Add_Click({
        try {
            $sel = $GridMultiDrives.SelectedItem
            if ($null -eq $sel -or [string]::IsNullOrWhiteSpace($sel.Remote)) { return }
            Invoke-HideSingleAccountDrive -TargetRemote $sel.Remote
            Refresh-StudioHeader
        } catch {}
    })
}
if ($null -ne $CtxDriveRename) {
    $CtxDriveRename.Add_Click({
        try { $BtnRenameAccount.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) } catch {}
    })
}

$BtnRenameAccount.Add_Click({
    try {
        $sel = $GridMultiDrives.SelectedItem
        $targetRem = if ($null -ne $sel -and -not [string]::IsNullOrWhiteSpace($sel.Remote)) { $sel.Remote } else { $script:ActiveRemote }
        $curName = Get-AccountDisplayLabel -TargetRemote $targetRem
        $pTxt = [System.Security.SecurityElement]::Escape((L "renameAccPrompt"))
        $okTxt = [System.Security.SecurityElement]::Escape((L "renameAccSave"))
        $canTxt = [System.Security.SecurityElement]::Escape((L "btnCancel"))
        $body = @"
            <Grid>
                <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
                <TextBlock Grid.Row="0" Text="$pTxt" TextWrapping="Wrap" FontWeight="SemiBold" Foreground="#CBD5E1" Margin="0,0,0,8"/>
                <TextBox x:Name="TxtRenameAcc" Grid.Row="1" FlowDirection="LeftToRight" Height="32" Margin="0,0,0,16"/>
                <StackPanel Grid.Row="2" Orientation="Horizontal" HorizontalAlignment="Right">
                    <Button x:Name="BtnOkRename" Content="$okTxt" Background="#0284C7" BorderBrush="#38BDF8" Foreground="#FFFFFF" Margin="0,0,8,0"/>
                    <Button x:Name="BtnCanRename" Content="$canTxt"/>
                </StackPanel>
            </Grid>
"@
        $rw = New-AlphaModalWindow -Title (L "renameAccTitle") -ReqWidth 460 -ReqHeight 225 -Resizable $false -BodyXaml $body
        $tb = $rw.FindName("TxtRenameAcc")
        $tb.Text = $curName
        $doRename = {
            $newLabel = $tb.Text.Trim()
            $rw.Close()
            Set-AccountPref -Remote $targetRem -CustomName $newLabel
            if ([string]::IsNullOrWhiteSpace($newLabel)) { Ensure-RemoteAutoNameCached -TargetRemote $targetRem }
            $uInfo = Get-UnifiedMountInfo
            if ($null -ne $uInfo -and ($uInfo.Remotes.Count -eq 0 -or ($uInfo.Remotes -contains $targetRem))) {
                Invoke-RefreshActiveUnifiedPool -QuietExplorer
            } else {
                $sepLtr = Get-MountedLetterForRemote -TargetRemote $targetRem
                if ($null -ne $sepLtr) {
                    Invoke-ToggleMount -TargetRemote $targetRem -ForceUnmount -SilentToast
                    Invoke-ToggleMount -TargetRemote $targetRem -Letter $sepLtr -ForceMount -QuietExplorer
                }
            }
            Refresh-StudioHeader
        }
        $rw.FindName("BtnCanRename").Add_Click({ $rw.Close() })
        $rw.FindName("BtnOkRename").Add_Click($doRename)
        $rw.Add_KeyDown({
            param($s, $ke)
            if ($ke.Key -eq [System.Windows.Input.Key]::Escape) { $rw.Close() }
            elseif ($ke.Key -eq [System.Windows.Input.Key]::Enter) { & $doRename }
        })
        $rw.Add_ContentRendered({ try { $null = $tb.Focus(); $tb.SelectAll() } catch {} })
        [void]$rw.ShowDialog()
    } catch { Write-StudioLog "[ERR] $($_.Exception.Message)" }
})

$GridMultiDrives.AddHandler([System.Windows.Controls.Primitives.Selector]::SelectionChangedEvent, [System.Windows.Controls.SelectionChangedEventHandler]{
    param($s, $e)
    if ($script:IsRefreshing) { return }
    if ($e.OriginalSource -isnot [System.Windows.Controls.ComboBox]) { return }
    if ($e.RemovedItems.Count -eq 0) { return }
    try {
        $cb = [System.Windows.Controls.ComboBox]$e.OriginalSource
        $rem = if ($cb.Tag) { $cb.Tag.ToString() } else { "" }
        if ([string]::IsNullOrWhiteSpace($rem)) { return }
        $row = $script:MultiDriveItems | Where-Object { $_.Remote -eq $rem } | Select-Object -First 1
        if ($null -eq $row) { return }
        $disp = Get-AccountDisplayLabel -TargetRemote $rem

        if ($cb.Uid -eq "DriveLetter") {
            $newLtrRaw = if ($null -ne $cb.SelectedItem) { $cb.SelectedItem.ToString() } else { "" }
            if ([string]::IsNullOrWhiteSpace($newLtrRaw) -or $newLtrRaw -eq $row.SelectedLetter) { return }
            $starCh = [string][char]0x2605
            $hidCh  = [string][char]0x2298
            $hidLbl = L "driveChoiceHiddenShort" "$([char]0x2298) Off"
            if ($newLtrRaw -eq $hidLbl -or $newLtrRaw.StartsWith($hidCh)) {
                Invoke-HideSingleAccountDrive -TargetRemote $rem
                Refresh-StudioHeader
            } elseif ($newLtrRaw.StartsWith($starCh)) {
                Invoke-ShowSingleAccountDrive -TargetRemote $rem -Mode "Unified" -QuietExplorer
                Refresh-StudioHeader
            } else {
                Invoke-ShowSingleAccountDrive -TargetRemote $rem -Mode "Separate" -Letter $newLtrRaw.ToUpperInvariant() -QuietExplorer
                Refresh-StudioHeader
            }
        } elseif ($cb.Uid -eq "BackupTarget") {
            $selObj = $cb.SelectedItem
            if ($null -eq $selObj -or -not $selObj.PSObject.Properties["Value"]) { return }
            $newT = $selObj.Value.ToString()
            if ($newT -eq "Mixed" -or $newT -eq $row.SelectedTargetValue) { return }
            Set-AccountPref -Remote $rem -DefaultTargetMode $newT
            $fList = @(Get-SyncFolders -TargetRemote $rem)
            if ($fList.Count -gt 0) {
                foreach ($f in $fList) { $f.TargetMode = $newT }
                Save-SyncFolders -Folders $fList -TargetRemote $rem
            }
            Write-StudioLog -Msg "[OK] Updated backup destination for '$disp' to '$newT' ($($fList.Count) folder(s))." -TargetRemote $rem
            Refresh-StudioHeader
        } elseif ($cb.Uid -eq "MountScope") {
            $selObj = $cb.SelectedItem
            if ($null -eq $selObj -or -not $selObj.PSObject.Properties["Value"]) { return }
            $newSc = $selObj.Value.ToString()
            if ($newSc -eq $row.SelectedScopeValue) { return }
            Set-AccountPref -Remote $rem -MountScope $newSc
            $activeLtr = Get-MountedLetterForRemote -TargetRemote $rem
            if ($null -ne $activeLtr) {
                Write-StudioLog -Msg "Remounting '$disp' on $activeLtr with view scope '$newSc'..." -TargetRemote $rem
                Invoke-UiPump
                Invoke-ToggleMount -TargetRemote $rem -ForceUnmount
                Invoke-ToggleMount -TargetRemote $rem -Letter $activeLtr -ForceMount -QuietExplorer
            } else {
                $uInfo = Get-UnifiedMountInfo
                if ($null -ne $uInfo -and ($uInfo.Remotes.Count -eq 0 -or ($uInfo.Remotes -contains $rem))) {
                    Invoke-RefreshActiveUnifiedPool -QuietExplorer
                }
            }
            Refresh-StudioHeader
        }
    } catch {}
})

$GridMultiDrives.Add_MouseDoubleClick({
    param($s, $e)
    try {
        if (Test-EventFromInputControl -Source $e.OriginalSource) { return }
        $sel = $GridMultiDrives.SelectedItem
        if ($null -eq $sel) { return }
        if (-not [string]::IsNullOrWhiteSpace($sel.Letter) -and (Test-Path -LiteralPath "$($sel.Letter)\")) {
            if ($sel.IsUnifiedRow) {
                $safeFolder = (($sel.DisplayName -replace '["=\\/:*?<>|]', '').Trim())
                $subDir = if (-not [string]::IsNullOrWhiteSpace($safeFolder)) { Join-Path "$($sel.Letter)\" $safeFolder } else { "" }
                if (-not [string]::IsNullOrWhiteSpace($subDir) -and (Test-Path -LiteralPath $subDir)) { Start-Process "explorer.exe" -ArgumentList "`"$subDir`"" }
                else { Start-Process "explorer.exe" -ArgumentList "$($sel.Letter)\" }
            } else {
                Start-Process "explorer.exe" -ArgumentList "$($sel.Letter)\"
            }
        } elseif (-not [string]::IsNullOrWhiteSpace($sel.Remote)) {
            $curA = Get-AccountDriveAssignment -TargetRemote $sel.Remote
            if ($curA -eq "Hidden") {
                Invoke-ShowSingleAccountDrive -TargetRemote $sel.Remote -Mode "Auto"
                Refresh-StudioHeader
            } elseif ($curA -eq "Unified") {
                Invoke-ShowSingleAccountDrive -TargetRemote $sel.Remote -Mode "Unified"
                Refresh-StudioHeader
            } else {
                $prefLtr = if ($sel.SelectedLetter -match '^[A-Z]:$') { $sel.SelectedLetter } else { "" }
                Invoke-ShowSingleAccountDrive -TargetRemote $sel.Remote -Mode "Separate" -Letter $prefLtr
                Refresh-StudioHeader
            }
        }
    } catch {}
})

# ==============================================================================
# ALL 6 LOCALIZED NATIVE-DARK MODALS
# ==============================================================================
$BtnAddAccount.Add_Click({
    try {
        $pTxt = [System.Security.SecurityElement]::Escape((L "addAccPrompt"))
        $okTxt = [System.Security.SecurityElement]::Escape((L "addAccContinue"))
        $canTxt = [System.Security.SecurityElement]::Escape((L "btnCancel"))
        $body = @"
            <Grid>
                <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
                <TextBlock Grid.Row="0" Text="$pTxt" TextWrapping="Wrap" FontWeight="SemiBold" Foreground="#CBD5E1" Margin="0,0,0,8"/>
                <TextBox x:Name="TxtNewProf" Grid.Row="1" FlowDirection="LeftToRight" Text="" Height="32" Margin="0,0,0,16"/>
                <StackPanel Grid.Row="2" Orientation="Horizontal" HorizontalAlignment="Right">
                    <Button x:Name="BtnOkProf" Content="$okTxt" Background="#0284C7" BorderBrush="#38BDF8" Foreground="#FFFFFF" Margin="0,0,8,0"/>
                    <Button x:Name="BtnCanProf" Content="$canTxt"/>
                </StackPanel>
            </Grid>
"@
        $aw = New-AlphaModalWindow -Title (L "addAccTitle") -ReqWidth 460 -ReqHeight 225 -Resizable $false -BodyXaml $body
        $tb = $aw.FindName("TxtNewProf")
        $doAddAcc = {
            $typedName = $tb.Text.Trim()
            $prevRem   = $script:ActiveRemote
            $newRemId  = Get-NextUniqueRemoteId -UserInput $typedName
            $aw.Close()
            $authOk = Invoke-GDriveAuth -TargetRemote $newRemId
            Clear-RcloneConfigDumpCache
            $script:CachedDriveRemotes = @()
            $remLive = @(Get-ConfiguredDriveRemotes -ForceRefresh)
            $script:CachedDriveRemotes = $remLive
            if ($authOk) {
                # Smart Email Deduplication: if this Google email is ALREADY linked to an existing remote,
                # refresh the existing remote's OAuth token instead of creating a duplicate account!
                $dupTarget = $null
                $dupEmail  = ""
                try {
                    $newIdent = Get-ConnectedGoogleIdentity -TargetRemote $newRemId
                    if ($null -ne $newIdent -and -not [string]::IsNullOrWhiteSpace($newIdent.Email) -and $newIdent.Email.Contains("@")) {
                        $dupEmail = $newIdent.Email.Trim()
                        $newUserShort = Format-EmailUsername -Email $dupEmail -FallbackRemote ""
                        foreach ($otherRem in @($remLive | Where-Object { $_ -ne $newRemId })) {
                            $oEmail = if ($script:IdentityCache.ContainsKey($otherRem) -and -not [string]::IsNullOrWhiteSpace($script:IdentityCache[$otherRem].Email)) { [string]$script:IdentityCache[$otherRem].Email } else { "" }
                            $oDisp  = Get-AccountDisplayLabel -TargetRemote $otherRem
                            if ((-not [string]::IsNullOrWhiteSpace($oEmail) -and $oEmail -ieq $dupEmail) -or (-not [string]::IsNullOrWhiteSpace($newUserShort) -and $oDisp -ieq $newUserShort)) {
                                $dupTarget = $otherRem
                                break
                            }
                        }
                    }
                } catch {}

                if (-not [string]::IsNullOrWhiteSpace($dupTarget)) {
                    try {
                        $dmpAll = Get-RcloneConfigDumpCached -ForceRefresh
                        $freshTok = if ($null -ne $dmpAll -and $dmpAll.PSObject.Properties[$newRemId] -and $dmpAll.$newRemId.PSObject.Properties["token"]) { [string]$dmpAll.$newRemId.token } else { "" }
                        if (-not [string]::IsNullOrWhiteSpace($freshTok)) {
                            $null = Invoke-RcloneCapture -Arguments "config update $(Format-WinArg $dupTarget) client_id `"`" client_secret `"`" token $(Format-WinArg $freshTok) --non-interactive" -TimeoutMs 15000
                        }
                        $null = Invoke-RcloneCapture -Arguments "config delete $(Format-WinArg $newRemId) --quiet" -TimeoutMs 15000
                        Clear-RcloneConfigDumpCache
                        if ($script:IdentityCache.ContainsKey($newRemId))  { $script:IdentityCache.Remove($newRemId) }
                        if ($script:LastAboutCache.ContainsKey($newRemId)) { $script:LastAboutCache.Remove($newRemId) }
                        if ($script:AuthExpiredRemotes.ContainsKey($dupTarget)) { $script:AuthExpiredRemotes.Remove($dupTarget) }
                        $script:AuthVerifiedRemotes[$dupTarget] = $true
                        $script:CachedDriveRemotes = @(Get-ConfiguredDriveRemotes -ForceRefresh)
                        $script:ActiveRemote = $dupTarget
                        $cfg = Get-Settings; $cfg.ActiveRemote = $dupTarget; Save-Settings -Obj $cfg
                        $null = Get-ConnectedGoogleIdentity -TargetRemote $dupTarget
                        Save-UiAccountCache
                        Refresh-ProfilesDropdown -ForceRefresh
                        Refresh-SidebarAccountsOverview -ForceRefresh
                        Refresh-SettingsAccountsList -ForceRefresh
                        Refresh-StudioHeader -ForceRefresh
                        Sync-RealTimeWatchers
                        Show-AlphaMessageBox -Message (LF "msgAccountDeduplicatedBody" @($dupEmail)) -Title (L "msgAccountDeduplicatedTitle" "Account Session Refreshed") -Buttons "OK" -Icon "Information" | Out-Null
                        return
                    } catch {}
                }

                $curLayout = (Get-Settings).DriveLayout
                $restoredProfile = $false
                if (-not [string]::IsNullOrWhiteSpace($dupEmail)) {
                    $restoredProfile = Restore-AccountEmailSnapshot -Email $dupEmail -TargetRemote $newRemId
                }
                if (-not $restoredProfile) {
                    Set-AccountPref -Remote $newRemId -UseJsonRules $false -JsonRulesPath (Get-DefaultPresetPath) -DriveAssignment $(if ($curLayout -eq "Unified") { "Unified" } else { "Separate" })
                }
                if (-not [string]::IsNullOrWhiteSpace($typedName)) {
                    Set-AccountPref -Remote $newRemId -CustomName $typedName
                } else {
                    Ensure-RemoteAutoNameCached -TargetRemote $newRemId
                }
                if (-not [string]::IsNullOrWhiteSpace($dupEmail)) {
                    Save-AccountEmailSnapshot -TargetRemote $newRemId -Email $dupEmail
                }
                if ($script:AuthExpiredRemotes.ContainsKey($newRemId)) { $script:AuthExpiredRemotes.Remove($newRemId) }
                $script:AuthVerifiedRemotes[$newRemId] = $true
                $script:ActiveRemote = $newRemId
                $cfg = Get-Settings; $cfg.ActiveRemote = $newRemId; Save-Settings -Obj $cfg
                if ($curLayout -eq "Unified" -and $null -ne (Get-UnifiedMountInfo)) {
                    Invoke-RefreshActiveUnifiedPool -ForceShow -QuietExplorer
                }
                Refresh-ProfilesDropdown -ForceRefresh
                Refresh-SidebarAccountsOverview -ForceRefresh
                Refresh-SettingsAccountsList -ForceRefresh
                Refresh-StudioHeader -ForceRefresh
                Sync-RealTimeWatchers
            } else {
                $script:ActiveRemote = $prevRem
                Refresh-ProfilesDropdown -ForceRefresh
                Refresh-SidebarAccountsOverview -ForceRefresh
                Refresh-SettingsAccountsList -ForceRefresh
                Refresh-StudioHeader -ForceRefresh
            }
        }
        $aw.FindName("BtnCanProf").Add_Click({ $aw.Close() })
        $aw.FindName("BtnOkProf").Add_Click($doAddAcc)
        $aw.Add_KeyDown({
            param($s, $ke)
            if ($ke.Key -eq [System.Windows.Input.Key]::Escape) { $aw.Close() }
            elseif ($ke.Key -eq [System.Windows.Input.Key]::Enter) { & $doAddAcc }
        })
        $aw.Add_ContentRendered({ try { $null = $tb.Focus() } catch {} })
        [void]$aw.ShowDialog()
    } catch { Write-StudioLog "[ERR] $($_.Exception.Message)" }
})

$BtnCustomClientId.Add_Click({
    try {
        if (-not (Test-GDriveConfigured -TargetRemote $script:ActiveRemote)) {
            Show-AlphaMessageBox -Message (L "msgSignInRequiredBody") -Title (L "msgSignInRequiredTitle") -Buttons "OK" -Icon "Information" | Out-Null
            return
        }
        $identApi = Get-ConnectedGoogleIdentity -TargetRemote $script:ActiveRemote -CacheOnly
        $resetVis = if ($null -ne $identApi -and [bool]$identApi.HasCustomClientId) { "Visible" } else { "Collapsed" }
        $resetT   = [System.Security.SecurityElement]::Escape((L "btnResetApiKey" "Remove Custom Key"))
        $descT    = [System.Security.SecurityElement]::Escape((L "apiKeyModalDesc"))
        $gcpHelpT = [System.Security.SecurityElement]::Escape((L "apiKeyGcpHelpBtn" "🔗 فتح Google Cloud Console لإنشاء أو إيجاد المفتاح"))
        $stepsRaw = L "apiKeyStepsGuide" "Quick Steps (1-2-3):`n1. Open Google Cloud Console & enable Google Drive API.`n2. Create Credentials -> OAuth client ID -> Desktop app.`n3. Paste Client ID & Secret below."
        $idT      = [System.Security.SecurityElement]::Escape((L "apiKeyClientIdLabel"))
        $secT     = [System.Security.SecurityElement]::Escape((L "apiKeySecretLabel"))
        $okT      = [System.Security.SecurityElement]::Escape((L "apiKeyApplyBtn"))
        $canT     = [System.Security.SecurityElement]::Escape((L "btnCancel"))
        $body = @"
            <Grid>
                <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
                <TextBlock Grid.Row="0" Text="$descT" TextWrapping="Wrap" Foreground="#94A3B8" FontSize="12" Margin="0,0,0,10"/>
                <Button x:Name="BtnOpenGcpConsole" Grid.Row="1" Content="$gcpHelpT" Background="#112240" BorderBrush="#1D4ED8" Foreground="#38BDF8" FontWeight="SemiBold" Height="28" Padding="12,0" Margin="0,0,0,10" HorizontalAlignment="Left" Cursor="Hand"/>
                <Border Grid.Row="2" Background="#0B1526" BorderBrush="#1E3A5F" BorderThickness="1" CornerRadius="8" Padding="12,10" Margin="0,0,0,14">
                    <StackPanel x:Name="PnlGcpSteps" Orientation="Vertical"/>
                </Border>
                <TextBlock Grid.Row="3" Text="$idT" FontWeight="SemiBold" Foreground="#CBD5E1" Margin="0,0,0,4"/>
                <TextBox x:Name="TxtCid" Grid.Row="4" FlowDirection="LeftToRight" Height="32" Margin="0,0,0,10"/>
                <TextBlock Grid.Row="5" Text="$secT" FontWeight="SemiBold" Foreground="#CBD5E1" Margin="0,0,0,4"/>
                <PasswordBox x:Name="TxtCsec" Grid.Row="6" FlowDirection="LeftToRight" Height="32" Background="#0D1525" Foreground="#E2E8F0" BorderBrush="#243550" BorderThickness="1" Padding="7,4" VerticalContentAlignment="Center" CaretBrush="#38BDF8" Margin="0,0,0,16"/>
                <DockPanel Grid.Row="7" LastChildFill="False">
                    <Button x:Name="BtnResetCid" DockPanel.Dock="Left" Visibility="$resetVis" Content="$resetT" Background="#3A171E" BorderBrush="#991B1B" Foreground="#FCA5A5" Cursor="Hand"/>
                    <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
                        <Button x:Name="BtnApplyCid" Content="$okT" Background="#10B981" BorderBrush="#34D399" Foreground="#FFFFFF" Margin="0,0,8,0"/>
                        <Button x:Name="BtnCloseCid" Content="$canT"/>
                    </StackPanel>
                </DockPanel>
            </Grid>
"@
        $cw = New-AlphaModalWindow -Title (L "apiKeyModalTitle") -ReqWidth 600 -ReqHeight 515 -Resizable $true -BodyXaml $body
        $pnlSteps = $cw.FindName("PnlGcpSteps")
        if ($null -ne $pnlSteps) {
            $bcSt = New-Object System.Windows.Media.BrushConverter
            $stepLines = @($stepsRaw -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
            for ($si = 0; $si -lt $stepLines.Count; $si++) {
                $lnTxt = $stepLines[$si].Trim()
                if ($si -eq 0 -and $lnTxt -notmatch '^\d+\.') {
                    $tbHdr = New-Object System.Windows.Controls.TextBlock
                    $tbHdr.Text = $lnTxt
                    $tbHdr.FontWeight = [System.Windows.FontWeights]::Bold
                    $tbHdr.FontSize = 12
                    $tbHdr.Foreground = $bcSt.ConvertFromString("#38BDF8")
                    $tbHdr.Margin = [System.Windows.Thickness]::new(0, 0, 0, 8)
                    [void]$pnlSteps.Children.Add($tbHdr)
                } else {
                    $numTok = ""
                    $bodyTok = $lnTxt
                    if ($lnTxt -match '^(\d+)\.\s*(.+)$') {
                        $numTok = $Matches[1]
                        $bodyTok = $Matches[2]
                    }
                    $dpRow = New-Object System.Windows.Controls.DockPanel
                    $dpRow.LastChildFill = $true
                    $dpRow.Margin = [System.Windows.Thickness]::new(0, 0, 0, $(if ($si -lt ($stepLines.Count - 1)) { 7 } else { 0 }))
                    if (-not [string]::IsNullOrWhiteSpace($numTok)) {
                        $bdNum = New-Object System.Windows.Controls.Border
                        $bdNum.Width = 20; $bdNum.Height = 20
                        $bdNum.CornerRadius = [System.Windows.CornerRadius]::new(10)
                        $bdNum.Background = $bcSt.ConvertFromString("#10243C")
                        $bdNum.BorderBrush = $bcSt.ConvertFromString("#38BDF8")
                        $bdNum.BorderThickness = [System.Windows.Thickness]::new(1)
                        $bdNum.VerticalAlignment = [System.Windows.VerticalAlignment]::Top
                        $bdNum.Margin = [System.Windows.Thickness]::new(0, 1, 8, 0)
                        [System.Windows.Controls.DockPanel]::SetDock($bdNum, [System.Windows.Controls.Dock]::Left)
                        $tbNum = New-Object System.Windows.Controls.TextBlock
                        $tbNum.Text = $numTok
                        $tbNum.FontSize = 10.5
                        $tbNum.FontWeight = [System.Windows.FontWeights]::Bold
                        $tbNum.Foreground = $bcSt.ConvertFromString("#38BDF8")
                        $tbNum.HorizontalAlignment = [System.Windows.HorizontalAlignment]::Center
                        $tbNum.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
                        $bdNum.Child = $tbNum
                        [void]$dpRow.Children.Add($bdNum)
                    }
                    $tbLine = New-Object System.Windows.Controls.TextBlock
                    $tbLine.Text = $bodyTok
                    $tbLine.TextWrapping = [System.Windows.TextWrapping]::Wrap
                    $tbLine.FontSize = 11.8
                    $tbLine.LineHeight = 19
                    $tbLine.Foreground = $bcSt.ConvertFromString("#E2E8F0")
                    $tbLine.VerticalAlignment = [System.Windows.VerticalAlignment]::Center
                    [void]$dpRow.Children.Add($tbLine)
                    [void]$pnlSteps.Children.Add($dpRow)
                }
            }
        }
        $tId = $cw.FindName("TxtCid"); $tSec = $cw.FindName("TxtCsec")
        $bOpenGcp = $cw.FindName("BtnOpenGcpConsole")
        if ($null -ne $bOpenGcp) {
            $bOpenGcp.Add_Click({
                try { [System.Diagnostics.Process]::Start((New-Object System.Diagnostics.ProcessStartInfo("https://console.cloud.google.com/apis/credentials") -Property @{ UseShellExecute = $true })) } catch {}
            })
        }
        $bResetCid = $cw.FindName("BtnResetCid")
        if ($null -ne $bResetCid) {
            $bResetCid.Add_Click({
                $cw.Close()
                $null = Invoke-RcloneCapture -Arguments "config update $(Format-WinArg $script:ActiveRemote) client_id `"`" client_secret `"`" --non-interactive" -TimeoutMs 15000
                Clear-RcloneConfigDumpCache
                $okRe = Invoke-GDriveAuth -TargetRemote $script:ActiveRemote
                if ($okRe) {
                    if ($script:AuthExpiredRemotes.ContainsKey($script:ActiveRemote)) { $script:AuthExpiredRemotes.Remove($script:ActiveRemote) }
                    $script:AuthVerifiedRemotes[$script:ActiveRemote] = $true
                }
                Refresh-StudioHeader -ForceRefresh
            })
        }
        $cw.FindName("BtnCloseCid").Add_Click({ $cw.Close() })
        $cw.FindName("BtnApplyCid").Add_Click({
            $cid = $tId.Text.Trim(); $csc = $tSec.Password.Trim()
            if ([string]::IsNullOrWhiteSpace($cid) -or [string]::IsNullOrWhiteSpace($csc) -or $cid -match '[\s"''\r\n]' -or $csc -match '[\s"''\r\n]') {
                Show-AlphaMessageBox -Message (L "msgMissingFieldsBody") -Title (L "msgMissingFieldsTitle") -Buttons "OK" -Icon "Warning" | Out-Null; return
            }
            $cw.Close()
            # Snapshot previous client_id/secret so cancelling OAuth rolls back cleanly without breaking the account
            $prevCid = ""; $prevCsc = ""
            try {
                $dmpPrev = Get-RcloneConfigDumpCached -ForceRefresh
                if ($null -ne $dmpPrev -and $dmpPrev.PSObject.Properties[$script:ActiveRemote]) {
                    if ($dmpPrev.($script:ActiveRemote).PSObject.Properties["client_id"])     { $prevCid = [string]$dmpPrev.($script:ActiveRemote).client_id }
                    if ($dmpPrev.($script:ActiveRemote).PSObject.Properties["client_secret"]) { $prevCsc = [string]$dmpPrev.($script:ActiveRemote).client_secret }
                }
            } catch {}
            $null = Invoke-RcloneCapture -Arguments "config update $(Format-WinArg $script:ActiveRemote) client_id $(Format-WinArg $cid) client_secret $(Format-WinArg $csc) --non-interactive" -TimeoutMs 15000
            Clear-RcloneConfigDumpCache
            $okAuth = Invoke-GDriveAuth -TargetRemote $script:ActiveRemote
            if (-not $okAuth) {
                $null = Invoke-RcloneCapture -Arguments "config update $(Format-WinArg $script:ActiveRemote) client_id $(Format-WinArg $prevCid) client_secret $(Format-WinArg $prevCsc) --non-interactive" -TimeoutMs 15000
                Clear-RcloneConfigDumpCache
            } else {
                if ($script:AuthExpiredRemotes.ContainsKey($script:ActiveRemote)) { $script:AuthExpiredRemotes.Remove($script:ActiveRemote) }
                $script:AuthVerifiedRemotes[$script:ActiveRemote] = $true
            }
            Refresh-StudioHeader -ForceRefresh
        })
        [void]$cw.ShowDialog()
    } catch { Write-StudioLog "[ERR] $($_.Exception.Message)" }
})

$BtnMount.Add_Click({
    try {
        if (-not (Test-GDriveConfigured -TargetRemote $script:ActiveRemote)) {
            $okAuth = Invoke-GDriveAuth -TargetRemote $script:ActiveRemote
            if (-not $okAuth) { Refresh-StudioHeader; return }
        }
        $letter = Get-SelectedDriveLetter
        $prefSep = if ($letter -match '^[A-Z]:$') { $letter } else { "" }
        Invoke-ToggleSingleAccountDrive -TargetRemote $script:ActiveRemote -PreferredLetter $prefSep
        Refresh-StudioHeader
    } catch { Write-StudioLog "[ERR] $($_.Exception.Message)" }
})

$BtnRefreshQuota.Add_Click({ try { Invoke-ScanFolderSizes } catch { Write-StudioLog "[ERR] $($_.Exception.Message)" } })

$BtnEmptyDriveTrash.Add_Click({
    try {
        if (-not (Test-GDriveConfigured -TargetRemote $script:ActiveRemote)) { return }
        $dispTrash = Get-AccountDisplayLabel -TargetRemote $script:ActiveRemote
        $warnT = [System.Security.SecurityElement]::Escape((LF "emptyTrashModalWarning" @($dispTrash)))
        $prmT  = [System.Security.SecurityElement]::Escape((L "emptyTrashModalPrompt"))
        $okT   = [System.Security.SecurityElement]::Escape((L "emptyTrashConfirmBtn"))
        $canT  = [System.Security.SecurityElement]::Escape((L "btnCancel"))
        $body = @"
            <Grid>
                <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
                <TextBlock Grid.Row="0" Text="$warnT" TextWrapping="Wrap" Foreground="#FCA5A5" FontWeight="Bold" FontSize="12.5" Margin="0,0,0,10"/>
                <TextBlock Grid.Row="1" Text="$prmT" TextWrapping="Wrap" Foreground="#CBD5E1" Margin="0,0,0,6"/>
                <TextBox x:Name="TxtConfirmEmpty" Grid.Row="2" FlowDirection="LeftToRight" Height="32" BorderBrush="#DC2626" Foreground="#FBBF24" Margin="0,0,0,16"/>
                <StackPanel Grid.Row="3" Orientation="Horizontal" HorizontalAlignment="Right">
                    <Button x:Name="BtnDoEmpty" Content="$okT" Background="#DC2626" BorderBrush="#F87171" Foreground="#FFFFFF" Margin="0,0,8,0" IsEnabled="False"/>
                    <Button x:Name="BtnCancelEmpty" Content="$canT"/>
                </StackPanel>
            </Grid>
"@
        $tw = New-AlphaModalWindow -Title (L "emptyTrashModalTitle") -ReqWidth 480 -ReqHeight 265 -Resizable $false -BodyXaml $body
        $tbConf = $tw.FindName("TxtConfirmEmpty"); $btnDo = $tw.FindName("BtnDoEmpty")
        $tbConf.Add_TextChanged({ $btnDo.IsEnabled = ($tbConf.Text.Trim() -ceq "EMPTY") })
        $tw.FindName("BtnCancelEmpty").Add_Click({ $tw.Close() })
        $btnDo.Add_Click({
            $tw.Close(); Invoke-UiPump
            $r = Invoke-RcloneCapture -Arguments "cleanup `"$($script:ActiveRemote):`" --quiet" -TimeoutMs 60000
            if ($r.ExitCode -eq 0) {
                Update-DriveQuotaDisplay
                Show-TrayToast -Title (L "toastTrashEmptyTitle") -Body (LF "toastTrashEmptyBody" @($dispTrash))
            }
        })
        [void]$tw.ShowDialog()
    } catch { Write-StudioLog "[ERR] $($_.Exception.Message)" }
})

$BtnCleanArchive.Add_Click({
    try {
        if (-not (Test-GDriveConfigured -TargetRemote $script:ActiveRemote)) { return }
        Invoke-UiPump
        $szRes = Invoke-RcloneCapture -Arguments "size `"$($script:ActiveRemote):_CloudSync_Trash_Archive`" --min-age 30d --json --quiet" -TimeoutMs 30000
        if ($szRes.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($szRes.StdOut)) {
            Show-AlphaMessageBox -Message (L "msgArchiveNoneBody") -Title (L "msgArchiveCleanTitle") -Buttons "OK" -Icon "Information" | Out-Null; return
        }
        $szObj = $szRes.StdOut | ConvertFrom-Json
        if ([int]$szObj.count -eq 0) {
            Show-AlphaMessageBox -Message (L "msgArchiveZeroBody") -Title (L "msgArchiveCleanTitle") -Buttons "OK" -Icon "Information" | Out-Null; return
        }
        $szFmt = Format-ByteSize ([double]$szObj.bytes)
        $ans = Show-AlphaMessageBox -Message (LF "msgArchiveConfirmBody" @($szObj.count, $szFmt)) -Title (L "msgArchiveConfirmTitle") -Buttons "YesNo" -Icon "Warning"
        if ($ans -eq [System.Windows.MessageBoxResult]::Yes) {
            Invoke-UiPump
            $delRes = Invoke-RcloneCapture -Arguments "delete `"$($script:ActiveRemote):_CloudSync_Trash_Archive`" --min-age 30d --quiet" -TimeoutMs 90000
            $rmdRes = Invoke-RcloneCapture -Arguments "rmdirs `"$($script:ActiveRemote):_CloudSync_Trash_Archive`" --leave-root --quiet" -TimeoutMs 30000
            if ($delRes.ExitCode -eq 0 -and $rmdRes.ExitCode -eq 0) { Update-DriveQuotaDisplay }
            else {
                $errCode = if ($delRes.ExitCode -ne 0) { $delRes.ExitCode } else { $rmdRes.ExitCode }
                $rawCleanErr = if (-not [string]::IsNullOrWhiteSpace($delRes.StdErr)) { $delRes.StdErr } else { $rmdRes.StdErr }
                $friendlyClean = Resolve-FriendlySyncError -FolderName "_CloudSync_Trash_Archive" -ExitCode $errCode -RawError $rawCleanErr
                Show-AlphaMessageBox -Message (LF "msgArchiveErrBody" @($friendlyClean.ShortStatus)) -Title (L "msgArchiveErrTitle") -Buttons "OK" -Icon "Error" | Out-Null
            }
        }
    } catch { Write-StudioLog "[ERR] $($_.Exception.Message)" }
})

$BtnOpenDriveWeb.Add_Click({ Start-Process "https://drive.google.com/drive/my-drive" })

$GridFolders.Add_Drop({
    param($sender, $e)
    try {
        if ($e.Data.GetDataPresent([System.Windows.DataFormats]::FileDrop)) {
            foreach ($p in $e.Data.GetData([System.Windows.DataFormats]::FileDrop)) {
                if (Test-Path -LiteralPath $p -PathType Container) { Add-LocalFolderToList -SelPath $p }
            }
        }
    } catch {}
})

$GridFolders.Add_SelectionChanged({
    $hasSel = ($null -ne $GridFolders.SelectedItem)
    $BtnRemoveFolder.IsEnabled = $hasSel; $BtnToggleTarget.IsEnabled = $hasSel; $BtnSyncSelected.IsEnabled = ($hasSel -and -not $script:IsSyncRunning)
})

$GridFolders.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, [System.Windows.RoutedEventHandler]{
    param($s, $e)
    if ($script:IsRefreshing) { return }
    if ($e.OriginalSource -is [System.Windows.Controls.CheckBox]) {
        try {
            $window.Dispatcher.BeginInvoke([Action]{
                try { Persist-GridCheckboxChanges; Sync-RealTimeWatchers } catch {}
            }, [System.Windows.Threading.DispatcherPriority]::Background) | Out-Null
        } catch {}
    }
})

$GridFolders.AddHandler([System.Windows.Controls.Primitives.Selector]::SelectionChangedEvent, [System.Windows.Controls.SelectionChangedEventHandler]{
    param($s, $e)
    if ($script:IsRefreshing) { return }
    if ($e.OriginalSource -isnot [System.Windows.Controls.ComboBox]) { return }
    if ($e.RemovedItems.Count -eq 0) { return }
    try {
        $cb = [System.Windows.Controls.ComboBox]$e.OriginalSource
        if ($cb.Uid -ne "FolderTarget") { return }
        $locPath = if ($cb.Tag) { $cb.Tag.ToString() } else { "" }
        $selObj  = $cb.SelectedItem
        if ([string]::IsNullOrWhiteSpace($locPath) -or $null -eq $selObj -or -not $selObj.PSObject.Properties["Value"]) { return }
        $newMode = $selObj.Value.ToString()
        Persist-GridCheckboxChanges
        $folders = @(Get-SyncFolders -TargetRemote $script:ActiveRemote)
        $changed = $false
        foreach ($f in $folders) {
            if ($f.LocalPath -ieq $locPath -and $f.TargetMode -ne $newMode) { $f.TargetMode = $newMode; $changed = $true }
        }
        if ($changed) {
            Save-SyncFolders -Folders $folders -TargetRemote $script:ActiveRemote
            Refresh-StudioHeader
        }
    } catch {}
})

$GridFolders.Add_MouseDoubleClick({
    param($s, $e)
    try {
        if (Test-EventFromInputControl -Source $e.OriginalSource) { return }
        $sel = $GridFolders.SelectedItem
        if ($null -ne $sel -and (Test-Path -LiteralPath $sel.LocalPath)) { Start-Process "explorer.exe" -ArgumentList "`"$($sel.LocalPath)`"" }
    } catch {}
})

$CtxSyncFolder.Add_Click({ if ($GridFolders.SelectedItem) { if ($script:IsGloballyPaused) { Set-GlobalSyncPaused -Paused $false -Silent }; Start-StudioBatch -Mode "Sync" -OnlyFolderPath $GridFolders.SelectedItem.LocalPath } })
$CtxDryRunFolder.Add_Click({ if ($GridFolders.SelectedItem) { Start-StudioBatch -Mode "DryRun" -OnlyFolderPath $GridFolders.SelectedItem.LocalPath } })
$CtxRestoreFolder.Add_Click({ if ($GridFolders.SelectedItem) { Invoke-SafeRestoreDialog -OnlyFolderPath $GridFolders.SelectedItem.LocalPath } })
$CtxOpenLocal.Add_Click({ if ($GridFolders.SelectedItem -and (Test-Path -LiteralPath $GridFolders.SelectedItem.LocalPath)) { Start-Process "explorer.exe" -ArgumentList "`"$($GridFolders.SelectedItem.LocalPath)`"" } })
$CtxSwitchTarget.Add_Click({ $BtnToggleTarget.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) })
$CtxRemoveFolder.Add_Click({ $BtnRemoveFolder.RaiseEvent((New-Object System.Windows.RoutedEventArgs([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent))) })

$BtnSyncSelected.Add_Click({ try { if ($GridFolders.SelectedItem) { if ($script:IsGloballyPaused) { Set-GlobalSyncPaused -Paused $false -Silent }; Start-StudioBatch -Mode "Sync" -OnlyFolderPath $GridFolders.SelectedItem.LocalPath } } catch {} })

$BtnToggleTarget.Add_Click({
    try {
        $sel = $GridFolders.SelectedItem; if ($null -eq $sel) { return }
        Persist-GridCheckboxChanges
        $folders = @(Get-SyncFolders -TargetRemote $script:ActiveRemote)
        foreach ($f in $folders) {
            if ($f.LocalPath -ieq $sel.LocalPath) { $f.TargetMode = if ($f.TargetMode -eq "My Computer") { "My Drive" } else { "My Computer" } }
        }
        Save-SyncFolders -Folders $folders -TargetRemote $script:ActiveRemote; Refresh-StudioHeader
    } catch {}
})

$BtnAddFolder.Add_Click({
    try {
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        $dlg.Description = L "browseFolderDesc"
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { Add-LocalFolderToList -SelPath $dlg.SelectedPath }
    } catch {}
})

$BtnRemoveFolder.Add_Click({
    try {
        $sel = $GridFolders.SelectedItem; if ($null -eq $sel) { return }
        Persist-GridCheckboxChanges
        $folders = @(Get-SyncFolders -TargetRemote $script:ActiveRemote | Where-Object { $_.LocalPath -ine $sel.LocalPath })
        Save-SyncFolders -Folders $folders -TargetRemote $script:ActiveRemote
        $stillUsedElsewhere = $false
        foreach ($otherRem in @(Get-ConfiguredDriveRemotes | Where-Object { $_ -ne $script:ActiveRemote })) {
            if (@(Get-SyncFolders -TargetRemote $otherRem | Where-Object { $_.LocalPath -ieq $sel.LocalPath }).Count -gt 0) {
                $stillUsedElsewhere = $true; break
            }
        }
        if (-not $stillUsedElsewhere) { $null = Clear-SyncedFolderBadge -FolderPath $sel.LocalPath }
        Update-FoldersGrid
        Sync-RealTimeWatchers
    } catch {}
})

$ChkJsonRules.Add_Click({
    $curRules = Get-AccountRulesConfig -TargetRemote $script:ActiveRemote
    Set-AccountPref -Remote $script:ActiveRemote -UseJsonRules ([bool]$ChkJsonRules.IsChecked) -JsonRulesPath $curRules.JsonRulesPath
    Refresh-JsonRulesBanner
})

$CmbJsonPreset.Add_SelectionChanged({
    if ($script:IsRefreshing) { return }
    try {
        $tag = if ($CmbJsonPreset.SelectedItem -and $CmbJsonPreset.SelectedItem.Tag) { $CmbJsonPreset.SelectedItem.Tag.ToString() } else { "" }
        $targetFile = switch ($tag) { "dev" { Join-Path $PresetsDir "developer-default.json" } "creative" { Join-Path $PresetsDir "creative-media.json" } "general" { Join-Path $PresetsDir "general-backup.json" } default { $null } }
        if ($targetFile -and (Test-Path -LiteralPath $targetFile)) {
            Set-AccountPref -Remote $script:ActiveRemote -UseJsonRules $true -JsonRulesPath $targetFile
            $ChkJsonRules.IsChecked = $true; Refresh-JsonRulesBanner
        }
    } catch {}
})

$BtnLoadJsonRules.Add_Click({
    try {
        $ofd = New-Object System.Windows.Forms.OpenFileDialog
        $ofd.Title = L "openRulesTitle"; $ofd.Filter = L "openRulesFilter"; $ofd.InitialDirectory = $PresetsDir
        if ($ofd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            Set-AccountPref -Remote $script:ActiveRemote -UseJsonRules $true -JsonRulesPath $ofd.FileName
            $ChkJsonRules.IsChecked = $true; $script:IsRefreshing = $true; $CmbJsonPreset.SelectedIndex = 3; $script:IsRefreshing = $false
            Refresh-JsonRulesBanner
        }
    } catch {}
})

$BtnEditJsonRules.Add_Click({
    try {
        $rCfg = Get-AccountRulesConfig -TargetRemote $script:ActiveRemote
        $rulesPath = $rCfg.JsonRulesPath
        if (-not (Test-Path -LiteralPath $rulesPath)) { $rulesPath = Get-DefaultPresetPath }
        $hdrT = [System.Security.SecurityElement]::Escape((L "rulesEditorHeader"))
        $savT = [System.Security.SecurityElement]::Escape((L "rulesEditorSave"))
        $canT = [System.Security.SecurityElement]::Escape((L "btnCancel"))
        $body = @"
            <Grid>
                <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
                <TextBlock Grid.Row="0" Text="$hdrT" TextWrapping="Wrap" FontSize="12" FontWeight="Bold" Foreground="#38BDF8" Margin="0,0,0,10"/>
                <TextBox x:Name="TxtJsonEditor" Grid.Row="1" FlowDirection="LeftToRight" TextAlignment="Left" VerticalContentAlignment="Top" MinHeight="340" Background="#070C15" Foreground="#4ADE80"
                         FontFamily="Consolas" FontSize="12" AcceptsReturn="True" TextWrapping="NoWrap" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto" Padding="10"/>
                <StackPanel Grid.Row="2" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0">
                    <Button x:Name="BtnSaveJson" Content="$savT" Background="#10B981" BorderBrush="#34D399" Foreground="#FFFFFF" Margin="0,0,10,0"/>
                    <Button x:Name="BtnCancelJson" Content="$canT"/>
                </StackPanel>
            </Grid>
"@
        $edWin = New-AlphaModalWindow -Title (LF "rulesEditorTitle" @((Split-Path -Leaf $rulesPath))) -ReqWidth 700 -ReqHeight 540 -Resizable $true -BodyXaml $body
        $txtEd = $edWin.FindName("TxtJsonEditor")
        if (Test-Path -LiteralPath $rulesPath) { $txtEd.Text = [System.IO.File]::ReadAllText($rulesPath, [System.Text.Encoding]::UTF8) }
        $edWin.FindName("BtnSaveJson").Add_Click({
            try {
                $null = $txtEd.Text | ConvertFrom-Json
                $savePath = $rulesPath
                $isBundled = (-not [string]::IsNullOrWhiteSpace($PresetsDir) -and $rulesPath.StartsWith($PresetsDir, [System.StringComparison]::OrdinalIgnoreCase))
                if ($isBundled) {
                    $savePath = Join-Path $AppDataDir "rules-$(Get-SanitizedName $script:ActiveRemote).json"
                }
                [System.IO.File]::WriteAllText($savePath, $txtEd.Text, (New-Object System.Text.UTF8Encoding($false)))
                if ($isBundled) {
                    Set-AccountPref -Remote $script:ActiveRemote -UseJsonRules $true -JsonRulesPath $savePath
                    $ChkJsonRules.IsChecked = $true
                    $script:IsRefreshing = $true; $CmbJsonPreset.SelectedIndex = 3; $script:IsRefreshing = $false
                }
                Refresh-JsonRulesBanner; $edWin.Close()
            } catch { Show-AlphaMessageBox -Message (LF "msgRulesSyntaxErrBody" @($_.Exception.Message)) -Title (L "msgRulesSyntaxErrTitle") -Buttons "OK" -Icon "Error" | Out-Null }
        })
        $edWin.FindName("BtnCancelJson").Add_Click({ $edWin.Close() })
        [void]$edWin.ShowDialog()
    } catch {}
})

if ($null -ne $BtnPickExclusions) {
    $BtnPickExclusions.Add_Click({
        try {
            $rCfg = Get-AccountRulesConfig -TargetRemote $script:ActiveRemote
            $rulesPath = $rCfg.JsonRulesPath
            if (-not (Test-Path -LiteralPath $rulesPath)) { $rulesPath = Get-DefaultPresetPath }
            $currentRulesObj = $null
            if (Test-Path -LiteralPath $rulesPath) {
                try { $currentRulesObj = [System.IO.File]::ReadAllText($rulesPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json } catch {}
            }
            if ($null -eq $currentRulesObj) {
                $currentRulesObj = [PSCustomObject]@{
                    schemaVersion        = "1.0"
                    presetName           = "Custom Exclusions"
                    description          = "User-defined manual file and directory exclusion rules."
                    enabled              = $true
                    excludeDirectories   = @()
                    excludeFiles         = @()
                    customRclonePatterns = @()
                }
            }

            $excludedItems = New-Object System.Collections.ObjectModel.ObservableCollection[object]
            
            if ($currentRulesObj.excludeDirectories) {
                foreach ($d in $currentRulesObj.excludeDirectories) {
                    if (-not [string]::IsNullOrWhiteSpace($d)) {
                        $excludedItems.Add([PSCustomObject]@{
                            Type       = (L "lblExclusionTypeFolder" "Folder")
                            Pattern    = $d.ToString()
                            TypeBrush  = "#38BDF8"
                            TypeBg     = "#0E243A"
                        })
                    }
                }
            }
            if ($currentRulesObj.excludeFiles) {
                foreach ($f in $currentRulesObj.excludeFiles) {
                    if (-not [string]::IsNullOrWhiteSpace($f)) {
                        $excludedItems.Add([PSCustomObject]@{
                            Type       = (L "lblExclusionTypeFile" "File")
                            Pattern    = $f.ToString()
                            TypeBrush  = "#4ADE80"
                            TypeBg     = "#0F291E"
                        })
                    }
                }
            }
            if ($currentRulesObj.customRclonePatterns) {
                foreach ($p in $currentRulesObj.customRclonePatterns) {
                    if (-not [string]::IsNullOrWhiteSpace($p)) {
                        $excludedItems.Add([PSCustomObject]@{
                            Type       = "Pattern"
                            Pattern    = $p.ToString()
                            TypeBrush  = "#C084FC"
                            TypeBg     = "#241438"
                        })
                    }
                }
            }

            $e = { param($k, $fb) [System.Security.SecurityElement]::Escape((L $k $fb)) }
            $body = @"
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/>
                        <RowDefinition Height="*"/>
                        <RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>
                    
                    <TextBlock Grid.Row="0" Text="$(& $e 'manualExclusionsDesc' 'Select files or folders to exclude from sync.')" TextWrapping="Wrap" Foreground="#94A3B8" FontSize="12" Margin="0,0,0,12"/>
                    
                    <WrapPanel Grid.Row="1" Orientation="Horizontal" Margin="0,0,0,12">
                        <Button x:Name="BtnDlgAddFiles" Content="$(& $e 'btnAddFilesExclude' '+ Exclude Files (Multi-Select)...')" Background="#0F291E" BorderBrush="#10B981" Foreground="#4ADE80" FontWeight="SemiBold" Padding="12,5" Margin="0,2,8,2" Cursor="Hand"/>
                        <Button x:Name="BtnDlgAddFolder" Content="$(& $e 'btnAddFolderExclude' '+ Exclude Folder...')" Background="#0E243A" BorderBrush="#0284C7" Foreground="#38BDF8" FontWeight="SemiBold" Padding="12,5" Margin="0,2,8,2" Cursor="Hand"/>
                        <Button x:Name="BtnDlgAddPattern" Content="$(& $e 'btnAddPatternExclude' '+ Add Pattern...')" Background="#1E1B38" BorderBrush="#7C3AED" Foreground="#C084FC" FontWeight="SemiBold" Padding="12,5" Margin="0,2,0,2" Cursor="Hand"/>
                    </WrapPanel>
                    
                    <TextBlock Grid.Row="2" Text="$(& $e 'lblCurrentExclusions' 'Current exclusions list:')" FontWeight="SemiBold" Foreground="#CBD5E1" FontSize="12.5" Margin="0,0,0,6"/>
                    
                    <Border Grid.Row="3" Background="#070C15" BorderBrush="#1E2C42" BorderThickness="1" CornerRadius="8" Padding="6" Margin="0,0,0,14">
                        <ScrollViewer VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
                            <ItemsControl x:Name="LstDlgExclusions">
                                <ItemsControl.ItemTemplate>
                                    <DataTemplate>
                                        <Border Background="#0C1424" BorderBrush="#1E2F4A" BorderThickness="1" CornerRadius="6" Padding="8,5" Margin="0,0,0,5">
                                            <DockPanel LastChildFill="True">
                                                <Button Uid="BtnRemoveItem" Tag="{Binding Pattern}" DockPanel.Dock="Right" Content="&#x2715;" Width="24" Height="24" Background="#1C1824" BorderBrush="#5B2129" Foreground="#F87171" FontWeight="Bold" FontSize="11" Padding="0" Cursor="Hand" Margin="6,0,0,0" ToolTip="Remove exclusion"/>
                                                <Border DockPanel.Dock="Left" Background="{Binding TypeBg}" BorderThickness="0" CornerRadius="4" Padding="6,2" Margin="0,0,8,0" VerticalAlignment="Center">
                                                    <TextBlock Text="{Binding Type}" Foreground="{Binding TypeBrush}" FontSize="10.5" FontWeight="Bold"/>
                                                </Border>
                                                <TextBlock Text="{Binding Pattern}" FlowDirection="LeftToRight" Foreground="#E2E8F0" FontSize="12" FontFamily="Consolas" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
                                            </DockPanel>
                                        </Border>
                                    </DataTemplate>
                                </ItemsControl.ItemTemplate>
                            </ItemsControl>
                        </ScrollViewer>
                    </Border>
                    
                    <StackPanel Grid.Row="4" Orientation="Horizontal" HorizontalAlignment="Right">
                        <Button x:Name="BtnDlgSave" Content="$(& $e 'btnSaveExclusions' 'Save &amp; Activate Exclusions')" Background="#10B981" BorderBrush="#34D399" Foreground="#FFFFFF" FontWeight="Bold" Padding="14,6" Margin="0,0,10,0" Cursor="Hand"/>
                        <Button x:Name="BtnDlgCancel" Content="$(& $e 'btnCancel' 'Cancel')" Padding="14,6" Cursor="Hand"/>
                    </StackPanel>
                </Grid>
"@
            $mWin = New-AlphaModalWindow -Title (L "titleManualExclusions" "Manual Files &amp; Folders Exclusion") -ReqWidth 680 -ReqHeight 540 -Resizable $true -BodyXaml $body
            $lstControl = $mWin.FindName("LstDlgExclusions")
            $lstControl.ItemsSource = $excludedItems

            $lstControl.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, [System.Windows.RoutedEventHandler]{
                param($s, $ev)
                try {
                    $btn = $ev.OriginalSource
                    while ($null -ne $btn -and $btn -isnot [System.Windows.Controls.Button]) {
                        if ($btn -is [System.Windows.Media.Visual] -or $btn -is [System.Windows.Media.Media3D.Visual3D]) { $btn = [System.Windows.Media.VisualTreeHelper]::GetParent($btn) }
                        else { $btn = [System.Windows.LogicalTreeHelper]::GetParent($btn) }
                    }
                    if ($null -ne $btn -and $btn.Uid -eq "BtnRemoveItem" -and $null -ne $btn.Tag) {
                        $patToRemove = $btn.Tag.ToString()
                        for ($k = $excludedItems.Count - 1; $k -ge 0; $k--) {
                            if ($excludedItems[$k].Pattern -eq $patToRemove) {
                                $excludedItems.RemoveAt($k)
                                break
                            }
                        }
                    }
                } catch {}
            })

            $bFiles = $mWin.FindName("BtnDlgAddFiles")
            if ($null -ne $bFiles) {
                $bFiles.Add_Click({
                    try {
                        $ofd = New-Object System.Windows.Forms.OpenFileDialog
                        $ofd.Title = L "btnAddFilesExclude" "Exclude Files"
                        $ofd.Filter = "All Files (*.*)|*.*"
                        $ofd.Multiselect = $true
                        $activeFolders = @(Get-SyncFolders -TargetRemote $script:ActiveRemote)
                        if ($activeFolders.Count -gt 0 -and (Test-Path -LiteralPath $activeFolders[0].LocalPath)) {
                            $ofd.InitialDirectory = $activeFolders[0].LocalPath
                        }
                        if ($ofd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
                            foreach ($fullF in $ofd.FileNames) {
                                $pat = Split-Path -Leaf $fullF
                                foreach ($fld in $activeFolders) {
                                    if ($fullF.StartsWith($fld.LocalPath, [System.StringComparison]::OrdinalIgnoreCase)) {
                                        $rel = $fullF.Substring($fld.LocalPath.Length).TrimStart('\', '/') -replace '\\', '/'
                                        if (-not [string]::IsNullOrWhiteSpace($rel)) { $pat = $rel; break }
                                    }
                                }
                                $exists = $false
                                foreach ($it in $excludedItems) { if ($it.Pattern -ieq $pat) { $exists = $true; break } }
                                if (-not $exists) {
                                    $excludedItems.Add([PSCustomObject]@{
                                        Type      = (L "lblExclusionTypeFile" "File")
                                        Pattern   = $pat
                                        TypeBrush = "#4ADE80"
                                        TypeBg    = "#0F291E"
                                    })
                                }
                            }
                        }
                    } catch {}
                })
            }

            $bFolder = $mWin.FindName("BtnDlgAddFolder")
            if ($null -ne $bFolder) {
                $bFolder.Add_Click({
                    try {
                        $fbd = New-Object System.Windows.Forms.FolderBrowserDialog
                        $fbd.Description = L "btnAddFolderExclude" "Exclude Folder"
                        $activeFolders = @(Get-SyncFolders -TargetRemote $script:ActiveRemote)
                        if ($activeFolders.Count -gt 0 -and (Test-Path -LiteralPath $activeFolders[0].LocalPath)) {
                            $fbd.SelectedPath = $activeFolders[0].LocalPath
                        }
                        if ($fbd.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
                            $chosen = $fbd.SelectedPath
                            $pat = Split-Path -Leaf $chosen
                            foreach ($fld in $activeFolders) {
                                if ($chosen.StartsWith($fld.LocalPath, [System.StringComparison]::OrdinalIgnoreCase)) {
                                    $rel = $chosen.Substring($fld.LocalPath.Length).TrimStart('\', '/') -replace '\\', '/'
                                    if (-not [string]::IsNullOrWhiteSpace($rel)) { $pat = $rel; break }
                                }
                            }
                            $exists = $false
                            foreach ($it in $excludedItems) { if ($it.Pattern -ieq $pat) { $exists = $true; break } }
                            if (-not $exists) {
                                $excludedItems.Add([PSCustomObject]@{
                                    Type      = (L "lblExclusionTypeFolder" "Folder")
                                    Pattern   = $pat
                                    TypeBrush = "#38BDF8"
                                    TypeBg    = "#0E243A"
                                })
                            }
                        }
                    } catch {}
                })
            }

            $bPat = $mWin.FindName("BtnDlgAddPattern")
            if ($null -ne $bPat) {
                $bPat.Add_Click({
                    try {
                        $promptBody = @"
                            <Grid>
                                <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
                                <TextBlock Grid.Row="0" Text="Enter file pattern or folder name (e.g. *.tmp, cache/**, *.log):" Foreground="#CBD5E1" Margin="0,0,0,8"/>
                                <TextBox x:Name="TxtCustomPat" Grid.Row="1" FlowDirection="LeftToRight" Height="32" Margin="0,0,0,14"/>
                                <StackPanel Grid.Row="2" Orientation="Horizontal" HorizontalAlignment="Right">
                                    <Button x:Name="BtnOkPat" Content="Add" Background="#0284C7" BorderBrush="#38BDF8" Foreground="#FFFFFF" Margin="0,0,8,0"/>
                                    <Button x:Name="BtnCanPat" Content="Cancel"/>
                                </StackPanel>
                            </Grid>
"@
                        $pWin = New-AlphaModalWindow -Title (L "btnAddPatternExclude" "+ Add Pattern") -ReqWidth 440 -ReqHeight 200 -Resizable $false -BodyXaml $promptBody
                        $txtP = $pWin.FindName("TxtCustomPat")
                        $doAddP = {
                            $pVal = $txtP.Text.Trim()
                            if (-not [string]::IsNullOrWhiteSpace($pVal)) {
                                $pWin.Close()
                                $isDir = $pVal.EndsWith("/**") -or (-not $pVal.Contains(".") -and -not $pVal.Contains("*"))
                                $excludedItems.Add([PSCustomObject]@{
                                    Type      = if ($isDir) { (L "lblExclusionTypeFolder" "Folder") } else { (L "lblExclusionTypeFile" "File") }
                                    Pattern   = $pVal
                                    TypeBrush = if ($isDir) { "#38BDF8" } else { "#C084FC" }
                                    TypeBg    = if ($isDir) { "#0E243A" } else { "#241438" }
                                })
                            }
                        }
                        $pWin.FindName("BtnOkPat").Add_Click($doAddP)
                        $pWin.FindName("BtnCanPat").Add_Click({ $pWin.Close() })
                        $pWin.Add_KeyDown({ param($s, $ke) if ($ke.Key -eq [System.Windows.Input.Key]::Enter) { & $doAddP } })
                        $pWin.Add_ContentRendered({ try { $txtP.Focus() } catch {} })
                        [void]$pWin.ShowDialog()
                    } catch {}
                })
            }

            $bSave = $mWin.FindName("BtnDlgSave")
            if ($null -ne $bSave) {
                $bSave.Add_Click({
                    try {
                        $dirs = New-Object System.Collections.Generic.List[string]
                        $files = New-Object System.Collections.Generic.List[string]
                        $pats = New-Object System.Collections.Generic.List[string]

                        $typeFolderLbl = (L "lblExclusionTypeFolder" "Folder")
                        $typeFileLbl   = (L "lblExclusionTypeFile" "File")

                        foreach ($it in $excludedItems) {
                            $p = $it.Pattern.Trim()
                            if ([string]::IsNullOrWhiteSpace($p)) { continue }
                            if ($it.Type -eq $typeFolderLbl -or $it.Type -eq "Folder") {
                                $cleanD = $p.TrimEnd('/').Replace('/**', '')
                                if (-not $dirs.Contains($cleanD)) { $dirs.Add($cleanD) }
                            } elseif ($it.Type -eq $typeFileLbl -or $it.Type -eq "File") {
                                if (-not $files.Contains($p)) { $files.Add($p) }
                            } else {
                                if (-not $pats.Contains($p)) { $pats.Add($p) }
                            }
                        }

                        $rulesObj = [ordered]@{
                            schemaVersion        = "1.0"
                            presetName           = "Custom Exclusions"
                            description          = "User-defined manual file and directory exclusion rules."
                            enabled              = $true
                            excludeDirectories   = @($dirs)
                            excludeFiles         = @($files)
                            customRclonePatterns = @($pats)
                        }

                        $saveJson = $rulesObj | ConvertTo-Json -Depth 6
                        $savePath = Join-Path $AppDataDir "rules-$(Get-SanitizedName $script:ActiveRemote).json"
                        [System.IO.File]::WriteAllText($savePath, $saveJson, (New-Object System.Text.UTF8Encoding($false)))

                        Set-AccountPref -Remote $script:ActiveRemote -UseJsonRules $true -JsonRulesPath $savePath
                        $ChkJsonRules.IsChecked = $true
                        $script:IsRefreshing = $true
                        $CmbJsonPreset.SelectedIndex = 3
                        $script:IsRefreshing = $false
                        
                        Build-SafeExcludeFile -TargetRemote $script:ActiveRemote | Out-Null
                        Save-AccountEmailSnapshot -TargetRemote $script:ActiveRemote
                        Refresh-JsonRulesBanner
                        $mWin.Close()
                        Show-AlphaMessageBox -Message (L "msgExclusionsSaved" "Exclusion rules saved and activated successfully!") -Title (L "titleManualExclusions") -Buttons "OK" -Icon "Information" | Out-Null
                    } catch {
                        Show-AlphaMessageBox -Message $_.Exception.Message -Title (L "titleManualExclusions") -Buttons "OK" -Icon "Error" | Out-Null
                    }
                })
            }

            $bCancel = $mWin.FindName("BtnDlgCancel")
            if ($null -ne $bCancel) {
                $bCancel.Add_Click({ $mWin.Close() })
            }

            [void]$mWin.ShowDialog()
        } catch {
            Write-StudioLog "[ERR] Manual Exclusions picker: $($_.Exception.Message)"
        }
    })
}

$BtnOpenScheduler.Add_Click({
    try {
        $e = { param($k) [System.Security.SecurityElement]::Escape((L $k)) }
        $body = @"
            <Grid>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>
                <TextBlock Grid.Row="0" Text="$(& $e 'schedModalHeader')" TextWrapping="Wrap" FontSize="13.5" FontWeight="Bold" Foreground="#38BDF8" Margin="0,0,0,12"/>
                <StackPanel Grid.Row="1" Orientation="Horizontal" Margin="0,0,0,10">
                    <TextBlock Text="$(& $e 'schedTypeLabel')" Width="125" VerticalAlignment="Center" Foreground="#CBD5E1" FontWeight="SemiBold"/>
                    <ComboBox x:Name="CmbModalMode" Width="280" SelectedIndex="0">
                        <ComboBoxItem Content="$(& $e 'schedModeDaily')"/>
                        <ComboBoxItem Content="$(& $e 'schedModeOnce')"/>
                        <ComboBoxItem Content="$(& $e 'schedModeWeekly')"/>
                        <ComboBoxItem Content="$(& $e 'schedModeHourly')"/>
                    </ComboBox>
                </StackPanel>
                <StackPanel x:Name="PnlDate" Grid.Row="2" Orientation="Horizontal" Margin="0,0,0,10" Visibility="Collapsed">
                    <TextBlock Text="$(& $e 'schedDateLabel')" Width="125" VerticalAlignment="Center" Foreground="#CBD5E1" FontWeight="SemiBold"/>
                    <DatePicker x:Name="DpModalDate" FlowDirection="LeftToRight" Width="180" Height="30"/>
                </StackPanel>
                <DockPanel x:Name="PnlDays" Grid.Row="2" Margin="0,0,0,10" Visibility="Collapsed">
                    <TextBlock DockPanel.Dock="Left" Text="$(& $e 'schedDaysLabel')" Width="125" VerticalAlignment="Center" Foreground="#CBD5E1" FontWeight="SemiBold"/>
                    <WrapPanel Orientation="Horizontal" VerticalAlignment="Center">
                        <CheckBox x:Name="ChkMon" Content="$(& $e 'dayMon')" Margin="0,2,8,2" IsChecked="True"/>
                        <CheckBox x:Name="ChkTue" Content="$(& $e 'dayTue')" Margin="0,2,8,2"/>
                        <CheckBox x:Name="ChkWed" Content="$(& $e 'dayWed')" Margin="0,2,8,2"/>
                        <CheckBox x:Name="ChkThu" Content="$(& $e 'dayThu')" Margin="0,2,8,2" IsChecked="True"/>
                        <CheckBox x:Name="ChkFri" Content="$(& $e 'dayFri')" Margin="0,2,8,2"/>
                        <CheckBox x:Name="ChkSat" Content="$(& $e 'daySat')" Margin="0,2,8,2"/>
                        <CheckBox x:Name="ChkSun" Content="$(& $e 'daySun')" Margin="0,2,0,2"/>
                    </WrapPanel>
                </DockPanel>
                <StackPanel x:Name="PnlHours" Grid.Row="2" Orientation="Horizontal" Margin="0,0,0,10" Visibility="Collapsed">
                    <TextBlock Text="$(& $e 'schedRepeatLabel')" Width="125" VerticalAlignment="Center" Foreground="#CBD5E1" FontWeight="SemiBold"/>
                    <ComboBox x:Name="CmbInterval" Width="160" SelectedIndex="1">
                        <ComboBoxItem Content="$(& $e 'interval1h')"/>
                        <ComboBoxItem Content="$(& $e 'interval2h')"/>
                        <ComboBoxItem Content="$(& $e 'interval4h')"/>
                        <ComboBoxItem Content="$(& $e 'interval6h')"/>
                        <ComboBoxItem Content="$(& $e 'interval12h')"/>
                    </ComboBox>
                </StackPanel>
                <StackPanel Grid.Row="3" Orientation="Horizontal" Margin="0,0,0,12">
                    <TextBlock Text="$(& $e 'schedTimeLabel')" Width="125" VerticalAlignment="Center" Foreground="#CBD5E1" FontWeight="SemiBold" TextWrapping="Wrap"/>
                    <StackPanel Orientation="Horizontal" FlowDirection="LeftToRight" VerticalAlignment="Center">
                        <ComboBox x:Name="CmbHour12" Width="64"/>
                        <TextBlock Text=" : " FontSize="15" FontWeight="Bold" Foreground="#38BDF8" VerticalAlignment="Center"/>
                        <ComboBox x:Name="CmbMinute" Width="64"/>
                        <ComboBox x:Name="CmbAmPm" Width="74" Margin="8,0,0,0">
                            <ComboBoxItem Content="AM" Tag="AM"/>
                            <ComboBoxItem Content="PM" Tag="PM"/>
                        </ComboBox>
                    </StackPanel>
                </StackPanel>
                <TextBlock Grid.Row="4" Text="$(& $e 'schedBgNote')" TextWrapping="Wrap" Foreground="#94A3B8" FontSize="11.5" Margin="0,0,0,16"/>
                <StackPanel Grid.Row="5" Orientation="Horizontal" HorizontalAlignment="Right">
                    <Button x:Name="BtnApplySched" Content="$(& $e 'schedBtnSave')" Background="#10B981" BorderBrush="#34D399" Foreground="#FFFFFF" Margin="0,0,8,0"/>
                    <Button x:Name="BtnCancelSched" Content="$(& $e 'btnCancel')"/>
                </StackPanel>
            </Grid>
"@
        $sw = New-AlphaModalWindow -Title (L "schedModalTitle") -ReqWidth 540 -ReqHeight 410 -Resizable $false -BodyXaml $body
        $cmbM = $sw.FindName("CmbModalMode"); $pDate = $sw.FindName("PnlDate"); $pDays = $sw.FindName("PnlDays"); $pHrs = $sw.FindName("PnlHours")
        $dp = $sw.FindName("DpModalDate"); $dp.SelectedDate = (Get-Date); $dp.DisplayDateStart = (Get-Date)
        $cmbH = $sw.FindName("CmbHour12"); $cmbMn = $sw.FindName("CmbMinute"); $cmbAP = $sw.FindName("CmbAmPm"); $cmbInt = $sw.FindName("CmbInterval")
        foreach ($hr in 1..12) { [void]$cmbH.Items.Add(("{0:D2}" -f $hr)) }
        foreach ($mn in 0..59) { [void]$cmbMn.Items.Add(("{0:D2}" -f $mn)) }
        $cmbH.SelectedIndex = 10; $cmbMn.SelectedIndex = 0; $cmbAP.SelectedIndex = 1

        $cmbM.Add_SelectionChanged({
            $pDate.Visibility = if ($cmbM.SelectedIndex -eq 1) { "Visible" } else { "Collapsed" }
            $pDays.Visibility = if ($cmbM.SelectedIndex -eq 2) { "Visible" } else { "Collapsed" }
            $pHrs.Visibility  = if ($cmbM.SelectedIndex -eq 3) { "Visible" } else { "Collapsed" }
        })
        $sw.FindName("BtnCancelSched").Add_Click({ $sw.Close() })
        $sw.FindName("BtnApplySched").Add_Click({
            $h12 = [int]$cmbH.SelectedItem; $min = [int]$cmbMn.SelectedItem; $ampm = $cmbAP.SelectedItem.Tag.ToString()
            $time24 = Convert-Time12hTo24h -Hour12 $h12 -Minute $min -Period $ampm
            if ([string]::IsNullOrWhiteSpace($time24)) { Show-AlphaMessageBox -Message (L "schedInvalidTimeMsg") -Title (L "schedInvalidTimeTitle") -Buttons "OK" -Icon "Warning" | Out-Null; return }
            $idx = $cmbM.SelectedIndex
            $tp = $time24 -split ':'
            $baseDate = if ($idx -eq 1 -and $null -ne $dp.SelectedDate) { $dp.SelectedDate.Date } else { (Get-Date).Date }
            $startDt = $baseDate.AddHours([int]$tp[0]).AddMinutes([int]$tp[1])
            $daysBitmask = 0
            if ($idx -eq 2) {
                if ($sw.FindName("ChkSun").IsChecked) { $daysBitmask = $daysBitmask -bor 1 }
                if ($sw.FindName("ChkMon").IsChecked) { $daysBitmask = $daysBitmask -bor 2 }
                if ($sw.FindName("ChkTue").IsChecked) { $daysBitmask = $daysBitmask -bor 4 }
                if ($sw.FindName("ChkWed").IsChecked) { $daysBitmask = $daysBitmask -bor 8 }
                if ($sw.FindName("ChkThu").IsChecked) { $daysBitmask = $daysBitmask -bor 16 }
                if ($sw.FindName("ChkFri").IsChecked) { $daysBitmask = $daysBitmask -bor 32 }
                if ($sw.FindName("ChkSat").IsChecked) { $daysBitmask = $daysBitmask -bor 64 }
                if ($daysBitmask -eq 0) { $daysBitmask = 2 }
            }
            $hrsMap = @(1, 2, 4, 6, 12)
            $hrInt = if ($cmbInt.SelectedIndex -ge 0 -and $cmbInt.SelectedIndex -lt $hrsMap.Count) { $hrsMap[$cmbInt.SelectedIndex] } else { 2 }
            $schedRes = Set-AutoBackupScheduledTask -TargetRemote $script:ActiveRemote -ModeIndex $idx -StartDateTime $startDt -DaysBitmask $daysBitmask -HourlyInterval $hrInt
            if (-not $schedRes.Ok) {
                Write-StudioLog "[ERR] Schedule registration failed: $($schedRes.Error)"
                Show-AlphaMessageBox -Message $schedRes.Error -Title (L "schedModalTitle") -Buttons "OK" -Icon "Error" | Out-Null
                return
            }
            $sw.Close(); Refresh-StudioHeader
        })
        [void]$sw.ShowDialog()
    } catch {}
})

$BtnDisableSchedule.Add_Click({
    try { $null = Remove-AutoBackupScheduledTask -TargetRemote $script:ActiveRemote; Refresh-StudioHeader } catch {}
})

$BtnSyncToggle.Add_Click({
    try {
        if ($script:IsSyncRunning -and $script:SyncingRemote -eq $script:ActiveRemote) { Invoke-PauseOrStopSync }
        else {
            if ($script:IsGloballyPaused) { Set-GlobalSyncPaused -Paused $false -Silent }
            Start-StudioBatch -Mode "Sync"
        }
    } catch {}
})

function Invoke-HandleContextCommand {
    param([string]$ContextAction, [string]$FolderPath)
    try {
        if ([string]::IsNullOrWhiteSpace($FolderPath)) { return }
        $rawCtxPath = $FolderPath.Trim().Trim('"')
        try { $cleanPath = [System.IO.Path]::GetFullPath($rawCtxPath) } catch { $cleanPath = $rawCtxPath }
        if ($cleanPath.Length -gt 3) { $cleanPath = $cleanPath.TrimEnd('\') }
        if (-not (Test-Path -LiteralPath $cleanPath -PathType Container)) { return }

        # Helper to find which configured account currently tracks this folder
        $findTrackingRemote = {
            param([string]$TargetDir)
            $candRems = @($script:ActiveRemote) + @(Get-ConfiguredDriveRemotes | Where-Object { $_ -ne $script:ActiveRemote })
            foreach ($r in $candRems) {
                $hit = @(Get-SyncFolders -TargetRemote $r | Where-Object {
                    $fp = if ($_.LocalPath.Length -gt 3) { $_.LocalPath.TrimEnd('\') } else { $_.LocalPath }
                    $fp -ieq $TargetDir
                })
                if ($hit.Count -gt 0) { return $r }
            }
            return $null
        }

        if ($ContextAction -eq "ContextAdd") {
            $remotes = @(Get-ConfiguredDriveRemotes)
            if ($remotes.Count -eq 0) {
                Show-AlphaMessageBox -Message (L "msgNotConnectedBody") -Title (L "msgNotConnectedTitle") -Buttons "OK" -Icon "Warning" | Out-Null
                return
            }
            $cfg = Get-Settings
            $compLbl = if ([string]::IsNullOrWhiteSpace($cfg.ComputerLabel)) { "My Computer" } else { $cfg.ComputerLabel.Trim() }
            $accT  = [System.Security.SecurityElement]::Escape((L "ctxAddModalAccount" "Select Cloud Account:"))
            $dstT  = [System.Security.SecurityElement]::Escape((L "ctxAddModalDest" "Backup Destination:"))
            $d1T   = [System.Security.SecurityElement]::Escape((L "targetMyDrive" "My Drive"))
            $tCompLoc = L "targetMyComputer" "My Computer"
            $d2Raw = if ($compLbl -ine "My Computer" -and $compLbl -ine $tCompLoc) { "$tCompLoc ($compLbl)" } else { $tCompLoc }
            $d2T   = [System.Security.SecurityElement]::Escape($d2Raw)
            $okT   = [System.Security.SecurityElement]::Escape((L "addFolder" "+ Add Folder"))
            $canT  = [System.Security.SecurityElement]::Escape((L "btnCancel" "Cancel"))
            $pthE  = [System.Security.SecurityElement]::Escape($cleanPath)
            $body = @"
                <Grid>
                    <Grid.RowDefinitions>
                        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
                        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
                    </Grid.RowDefinitions>
                    <Border Grid.Row="0" Background="#0F1829" BorderBrush="#1E2C42" BorderThickness="1" CornerRadius="6" Padding="10,7" Margin="0,0,0,12">
                        <TextBlock Text="$pthE" FlowDirection="LeftToRight" Foreground="#38BDF8" FontFamily="Consolas" FontSize="11.5" TextTrimming="CharacterEllipsis" ToolTip="$pthE"/>
                    </Border>
                    <TextBlock Grid.Row="1" Text="$accT" FontWeight="SemiBold" Foreground="#CBD5E1" Margin="0,0,0,5"/>
                    <ComboBox x:Name="CmbCtxAcc" Grid.Row="2" Height="32" Margin="0,0,0,12"/>
                    <TextBlock Grid.Row="3" Text="$dstT" FontWeight="SemiBold" Foreground="#CBD5E1" Margin="0,0,0,5"/>
                    <ComboBox x:Name="CmbCtxDst" Grid.Row="4" Height="32" SelectedIndex="0" Margin="0,0,0,16">
                        <ComboBoxItem Content="$d1T" Tag="My Drive"/>
                        <ComboBoxItem Content="$d2T" Tag="My Computer"/>
                    </ComboBox>
                    <StackPanel Grid.Row="5" Orientation="Horizontal" HorizontalAlignment="Right">
                        <Button x:Name="BtnCtxOk" Content="$okT" Background="#0284C7" BorderBrush="#38BDF8" Foreground="#FFFFFF" Margin="0,0,8,0"/>
                        <Button x:Name="BtnCtxCancel" Content="$canT"/>
                    </StackPanel>
                </Grid>
"@
            $mw = New-AlphaModalWindow -Title (L "ctxAddModalTitle" "Add Folder to AlphaCloudSync") -ReqWidth 500 -ReqHeight 305 -Resizable $false -BodyXaml $body
            $cbA = $mw.FindName("CmbCtxAcc")
            $cbD = $mw.FindName("CmbCtxDst")
            $selIdx = 0; $iAcc = 0
            foreach ($rm in $remotes) {
                $ci = New-Object System.Windows.Controls.ComboBoxItem
                $ci.Content = Get-AccountDisplayLabel -TargetRemote $rm
                $ci.Tag = $rm
                $ci.FlowDirection = "LeftToRight"
                [void]$cbA.Items.Add($ci)
                if ($rm -eq $script:ActiveRemote) { $selIdx = $iAcc }
                $iAcc++
            }
            $cbA.SelectedIndex = $selIdx
            $mw.FindName("BtnCtxCancel").Add_Click({ $mw.Close() })
            $mw.FindName("BtnCtxOk").Add_Click({
                $chosenRem = if ($cbA.SelectedItem -and $cbA.SelectedItem.Tag) { $cbA.SelectedItem.Tag.ToString() } else { $script:ActiveRemote }
                $chosenDst = if ($cbD.SelectedItem -and $cbD.SelectedItem.Tag) { $cbD.SelectedItem.Tag.ToString() } else { "My Drive" }
                $mw.Close()
                if ($chosenRem -ne $script:ActiveRemote) { Switch-ActiveAccountRemote -TargetRemote $chosenRem }
                $folders = @(Get-SyncFolders -TargetRemote $chosenRem)
                $alreadyTracked = @($folders | Where-Object {
                    $fp = if ($_.LocalPath.Length -gt 3) { $_.LocalPath.TrimEnd('\') } else { $_.LocalPath }
                    $fp -ieq $cleanPath
                }).Count -gt 0
                if (-not $alreadyTracked) {
                    $leaf = Split-Path -Path $cleanPath -Leaf
                    if ([string]::IsNullOrWhiteSpace($leaf)) { $leaf = ($cleanPath.TrimEnd('\', ':') + "_Drive") }
                    $uniqueName = $leaf
                    $parentDir = Split-Path -Path $cleanPath -Parent
                    $parentLeaf = if (-not [string]::IsNullOrWhiteSpace($parentDir)) { Split-Path -Path $parentDir -Leaf } else { "" }
                    $existingNames = @($folders | ForEach-Object { $_.RemotePath.Trim('/').ToLowerInvariant() })
                    if ($existingNames -contains $uniqueName.ToLowerInvariant()) {
                        if (-not [string]::IsNullOrWhiteSpace($parentLeaf) -and ($existingNames -notcontains "$leaf ($parentLeaf)".ToLowerInvariant())) { $uniqueName = "$leaf ($parentLeaf)" }
                        else { $n = 2; while ($existingNames -contains "$leaf-$n".ToLowerInvariant()) { $n++ }; $uniqueName = "$leaf-$n" }
                    }
                    $folders += [PSCustomObject]@{
                        Enabled = $true; Name = $uniqueName; LocalPath = $cleanPath; TargetMode = $chosenDst; RemotePath = $uniqueName
                        LocalSize = "Click 'Scan'"; LocalBytes = 0.0; RemoteSize = "Click 'Scan'"; LastStatus = "Ready"
                    }
                    Save-SyncFolders -Folders $folders -TargetRemote $chosenRem
                    if ([bool](Get-Settings).ShowFolderBadges) { $null = Set-SyncedFolderBadge -FolderPath $cleanPath }
                    Update-FoldersGrid
                    Sync-RealTimeWatchers
                    Select-StudioTab "Folders"
                    Write-StudioLog -Msg "[OK] Added folder '$uniqueName' via Explorer right-click (Account: $(Get-AccountDisplayLabel -TargetRemote $chosenRem), Target: $chosenDst)." -TargetRemote $chosenRem
                }
            })
            [void]$mw.ShowDialog()
            return
        }

        $ownerRem = & $findTrackingRemote $cleanPath
        if ([string]::IsNullOrWhiteSpace($ownerRem)) {
            Show-AlphaMessageBox -Message (L "ctxFolderNotTracked" "This folder is not currently in your AlphaCloudSync backup list.") -Title "AlphaCloudSync" -Buttons "OK" -Icon "Information" | Out-Null
            return
        }
        if ($ownerRem -ne $script:ActiveRemote) { Switch-ActiveAccountRemote -TargetRemote $ownerRem }
        if ($ContextAction -eq "ContextSync") {
            if ($script:IsGloballyPaused) { Set-GlobalSyncPaused -Paused $false -Silent }
            Select-StudioTab "Activity"
            Start-StudioBatch -Mode "Sync" -OnlyFolderPath $cleanPath
        } elseif ($ContextAction -eq "ContextPreview") {
            Select-StudioTab "Activity"
            Start-StudioBatch -Mode "DryRun" -OnlyFolderPath $cleanPath
        } elseif ($ContextAction -eq "ContextRemove") {
            $folders = @(Get-SyncFolders -TargetRemote $ownerRem | Where-Object {
                $fp = if ($_.LocalPath.Length -gt 3) { $_.LocalPath.TrimEnd('\') } else { $_.LocalPath }
                $fp -ine $cleanPath
            })
            Save-SyncFolders -Folders $folders -TargetRemote $ownerRem
            $stillUsed = $false
            foreach ($otherRem in @(Get-ConfiguredDriveRemotes | Where-Object { $_ -ne $ownerRem })) {
                if (@(Get-SyncFolders -TargetRemote $otherRem | Where-Object {
                    $fp = if ($_.LocalPath.Length -gt 3) { $_.LocalPath.TrimEnd('\') } else { $_.LocalPath }
                    $fp -ieq $cleanPath
                }).Count -gt 0) { $stillUsed = $true; break }
            }
            if (-not $stillUsed) { $null = Clear-SyncedFolderBadge -FolderPath $cleanPath }
            Update-FoldersGrid
            Sync-RealTimeWatchers
            Select-StudioTab "Folders"
            Write-StudioLog -Msg "[OK] Removed folder '$cleanPath' from sync via Explorer right-click." -TargetRemote $ownerRem
        }
    } catch { Write-StudioLog "[ERR] Context action error: $($_.Exception.Message)" }
}

function Invoke-SafeRestoreDialog {
    param([string]$OnlyFolderPath = "")
    if (-not (Test-GDriveConfigured -TargetRemote $script:ActiveRemote)) {
        Show-AlphaMessageBox -Message (L "msgNotConnectedBody") -Title (L "msgNotConnectedTitle") -Buttons "OK" -Icon "Warning" | Out-Null; return
    }
    Persist-GridCheckboxChanges
    $targets = @(Get-SyncFolders -TargetRemote $script:ActiveRemote)
    if (-not [string]::IsNullOrWhiteSpace($OnlyFolderPath)) { $targets = @($targets | Where-Object { $_.LocalPath -ieq $OnlyFolderPath }) }
    else { $targets = @($targets | Where-Object { $_.Enabled -ne $false }) }
    if ($targets.Count -eq 0) { return }

    $hdrT  = [System.Security.SecurityElement]::Escape((L "restoreModalHeader"))
    $protT = [System.Security.SecurityElement]::Escape((L "restoreModalProtectionNotice"))
    $prvT  = [System.Security.SecurityElement]::Escape((L "restoreModalPreviewBtn"))
    $strT  = [System.Security.SecurityElement]::Escape((L "restoreModalStartBtn"))
    $canT  = [System.Security.SecurityElement]::Escape((L "btnCancel"))
    $body = @"
        <Grid>
            <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
            <TextBlock Grid.Row="0" Text="$hdrT" TextWrapping="Wrap" FontSize="13.5" FontWeight="Bold" Foreground="#38BDF8" Margin="0,0,0,8"/>
            <Border Grid.Row="1" Background="#0F1829" BorderBrush="#1E2C42" BorderThickness="1" CornerRadius="8" Padding="11" Margin="0,0,0,10" MinHeight="100">
                <ScrollViewer VerticalScrollBarVisibility="Auto">
                    <StackPanel Orientation="Vertical">
                        <TextBlock x:Name="TxtRestoreIntro" TextWrapping="Wrap" Foreground="#CBD5E1" FontWeight="SemiBold" FontSize="12" Margin="0,0,0,6"/>
                        <TextBlock x:Name="TxtRestoreList" FlowDirection="LeftToRight" TextWrapping="Wrap" Foreground="#E2E8F0" FontSize="11.5" FontFamily="Consolas"/>
                    </StackPanel>
                </ScrollViewer>
            </Border>
            <Border Grid.Row="2" Background="#0F291E" BorderBrush="#10B981" BorderThickness="1" CornerRadius="6" Padding="10,7" Margin="0,0,0,14">
                <TextBlock Text="$protT" TextWrapping="Wrap" Foreground="#4ADE80" FontSize="11.5"/>
            </Border>
            <WrapPanel Grid.Row="3" Orientation="Horizontal" HorizontalAlignment="Right">
                <Button x:Name="BtnResPreview" Content="$prvT" Margin="0,2,8,2"/>
                <Button x:Name="BtnResStart" Content="$strT" Background="#0284C7" BorderBrush="#38BDF8" Foreground="#FFFFFF" Margin="0,2,8,2"/>
                <Button x:Name="BtnResCancel" Content="$canT" Margin="0,2,0,2"/>
            </WrapPanel>
        </Grid>
"@
    $rw = New-AlphaModalWindow -Title (L "restoreModalTitle") -ReqWidth 620 -ReqHeight 390 -Resizable $true -BodyXaml $body
    $rw.FindName("TxtRestoreIntro").Text = LF "restoreModalListHeader" @($targets.Count)
    $rw.FindName("TxtRestoreList").Text  = ($targets | ForEach-Object { $effR = Resolve-EffectiveRemotePath $_; $pfx = if ($_.TargetMode -eq "My Computer") { "" } else { "My Drive/" }; "$([char]0x2022) $($_.Name)`r`n    ${pfx}${effR}  -->  $($_.LocalPath)" }) -join "`r`n"
    $rw.FindName("BtnResCancel").Add_Click({ $rw.Close() })
    $rw.FindName("BtnResPreview").Add_Click({ $rw.Close(); Start-StudioBatch -Mode "RestorePreview" -OnlyFolderPath $OnlyFolderPath })
    $rw.FindName("BtnResStart").Add_Click({ $rw.Close(); Start-StudioBatch -Mode "Restore" -OnlyFolderPath $OnlyFolderPath })
    [void]$rw.ShowDialog()
}

$BtnDryRun.Add_Click({ try { Start-StudioBatch -Mode "DryRun" } catch {} })
$BtnRestore.Add_Click({ try { Invoke-SafeRestoreDialog } catch {} })

function Start-CloudToCloudBatch {
    param(
        [string]$SourceRemote,
        [string]$SourcePath = "",
        [string]$DestRemote,
        [string]$DestPath = "",
        [ValidateSet("Copy", "Sync", "Move")][string]$TransferMode = "Copy",
        [switch]$DryRun
    )
    if ($script:IsSyncRunning) {
        Write-StudioLog -Msg "[INFO] A sync or transfer job is already running. Wait for it to finish or pause it first." -TargetRemote $script:ActiveRemote
        return
    }
    $cleanSrcPath = (($SourcePath -replace '["\\:*?<>|]', '/').Trim().Trim('/'))
    $cleanDstPath = (($DestPath   -replace '["\\:*?<>|]', '/').Trim().Trim('/'))
    if ($SourceRemote -ieq $DestRemote -and $cleanSrcPath -ieq $cleanDstPath) {
        Show-AlphaMessageBox -Message (L "c2cSameSourceDestMsg" "Source and destination cannot be identical.") -Title (L "c2cModalTitle" "Cloud-to-Cloud Transfer") -Buttons "OK" -Icon "Warning" | Out-Null
        return
    }

    $cfg = Get-Settings
    $spdFlags  = Get-SpeedFlagString -Preset $cfg.SpeedPreset
    $resilient = Get-ResilientRcloneFlags
    $dryFlag   = if ($DryRun) { "--dry-run" } else { "" }
    $dateStamp = (Get-Date).ToString("yyyy-MM-dd_HH-mm-ss")

    $srcSpec = if ([string]::IsNullOrWhiteSpace($cleanSrcPath)) { "${SourceRemote}:" } else { "${SourceRemote}:$cleanSrcPath" }
    $dstSpec = if ([string]::IsNullOrWhiteSpace($cleanDstPath)) { "${DestRemote}:" }   else { "${DestRemote}:$cleanDstPath" }
    $srcArg  = Format-WinArg $srcSpec
    $dstArg  = Format-WinArg $dstSpec

    $script:JobSeq++
    $jobLog = Join-Path $env:TEMP "alphacloudsync_c2c_${PID}_$($script:JobSeq).log"
    $logArg = Format-WinArg $jobLog
    $c2cFlags = "--drive-server-side-across-configs=true --drive-use-trash=true"

    if ($TransferMode -eq "Move") {
        $args = "move $srcArg $dstArg $c2cFlags --delete-empty-src-dirs $spdFlags $resilient $dryFlag --stats 1s -v --log-file $logArg"
    } elseif ($TransferMode -eq "Sync") {
        $trashPath = if ([string]::IsNullOrWhiteSpace($cleanDstPath)) { "_CloudSync_Trash_Archive/$dateStamp/Root" } else { "_CloudSync_Trash_Archive/$dateStamp/$cleanDstPath" }
        $trashArg  = Format-WinArg "${DestRemote}:$trashPath"
        $args = "sync $srcArg $dstArg --backup-dir $trashArg $c2cFlags $spdFlags $resilient $dryFlag --stats 1s -v --log-file $logArg"
    } else {
        $args = "copy $srcArg $dstArg $c2cFlags $spdFlags $resilient $dryFlag --stats 1s -v --log-file $logArg"
    }

    $srcLabel = Get-AccountDisplayLabel -TargetRemote $SourceRemote
    $dstLabel = Get-AccountDisplayLabel -TargetRemote $DestRemote
    $folderLabel = if (-not [string]::IsNullOrWhiteSpace($cleanSrcPath)) { "$srcLabel/$cleanSrcPath -> $dstLabel" } else { "$srcLabel -> $dstLabel" }
    $titleTag    = if ($DryRun) { L "jobTitleDryRun" } else { LF "jobTitleSync" @("CLOUD->CLOUD $TransferMode") }

    if ($DestRemote -ne $script:ActiveRemote) { Switch-ActiveAccountRemote -TargetRemote $DestRemote }
    $rt = Get-AccountRuntime -TargetRemote $DestRemote
    if ($rt.PSObject.Properties["RecentlyCompleted"] -and $null -ne $rt.RecentlyCompleted) { $rt.RecentlyCompleted.Clear() }
    $script:LastBatchMode = if ($DryRun) { "DryRun" } else { "Sync" }
    $script:LastBatchOnlyFolder = ""; $script:LastBatchIsAuto = $false; $script:BatchHadError = $false; $script:WasPausedByUser = $false
    $script:UploadedCount = 0; $rt.UploadedCount = 0; $rt.ArchivedCount = 0; $rt.PreviewCount = 0; $rt.WasPausedByUser = $false; $rt.LastOverallPct = 0.0
    $script:JobQueue.Clear()

    $qJob = [PSCustomObject]@{
        Remote        = $DestRemote
        Title         = $titleTag
        FolderName    = $folderLabel
        LocalPath     = $srcSpec
        TargetMode    = "My Drive"
        RemotePath    = $(if ([string]::IsNullOrWhiteSpace($cleanDstPath)) { "$dstLabel (Root)" } else { "$dstLabel/$cleanDstPath" })
        Arguments     = $args
        LogFile       = $jobLog
        FilesFromFile = $null
        Weight        = 1.0
    }
    $script:SyncingRemote = $DestRemote
    $script:BatchTotalFolders = 1; $script:BatchCurrentIndex = 0; $script:BatchCompletedWeight = 0.0; $script:BatchTotalWeight = 1.0
    $script:JobQueue.Enqueue($qJob)
    Select-StudioTab "Activity"
    Start-NextStudioJob
}

function Invoke-CloudToCloudTransferDialog {
    try {
        $remotes = @(Get-ConfiguredDriveRemotes)
        if ($remotes.Count -lt 2) {
            Show-AlphaMessageBox -Message (L "c2cNeedTwoAccountsBody" "Please connect at least two cloud accounts in Settings -> Accounts & Connections to transfer or copy files directly between accounts.") -Title (L "c2cModalTitle" "Cloud-to-Cloud Transfer") -Buttons "OK" -Icon "Information" | Out-Null
            return
        }
        $e = { param($k, $fb) [System.Security.SecurityElement]::Escape((L $k $fb)) }
        $body = @"
            <Grid>
                <Grid.RowDefinitions>
                    <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
                    <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
                </Grid.RowDefinitions>
                <TextBlock Grid.Row="0" Text="$(& $e 'c2cModalHeader' 'Direct Cloud-to-Cloud Transfer (Google Drive to Google Drive)')" TextWrapping="Wrap" FontSize="13.5" FontWeight="Bold" Foreground="#38BDF8" Margin="0,0,0,10"/>

                <Grid Grid.Row="1" Margin="0,0,0,10">
                    <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="12"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
                    <StackPanel Grid.Column="0" Orientation="Vertical">
                        <TextBlock Text="$(& $e 'c2cSourceAccount' 'From Source Account:')" FontWeight="SemiBold" Foreground="#CBD5E1" Margin="0,0,0,4"/>
                        <ComboBox x:Name="CmbC2CSrcAcc" Height="32"/>
                    </StackPanel>
                    <StackPanel Grid.Column="2" Orientation="Vertical">
                        <TextBlock Text="$(& $e 'c2cDestAccount' 'To Destination Account:')" FontWeight="SemiBold" Foreground="#CBD5E1" Margin="0,0,0,4"/>
                        <ComboBox x:Name="CmbC2CDstAcc" Height="32"/>
                    </StackPanel>
                </Grid>

                <StackPanel Grid.Row="2" Orientation="Vertical" Margin="0,0,0,10">
                    <DockPanel LastChildFill="False" Margin="0,0,0,4">
                        <TextBlock DockPanel.Dock="Left" Text="$(& $e 'c2cSourcePathLabel' 'Source Cloud Folder (leave empty for entire account):')" FontWeight="SemiBold" Foreground="#CBD5E1" VerticalAlignment="Center"/>
                        <Button x:Name="BtnC2CFetchDirs" DockPanel.Dock="Right" Content="$(& $e 'c2cBrowseCloudDirs' 'Load Cloud Folders')" FontSize="11" Padding="9,3"/>
                    </DockPanel>
                    <Grid>
                        <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="8"/><ColumnDefinition Width="180"/></Grid.ColumnDefinitions>
                        <TextBox x:Name="TxtC2CSrcPath" Grid.Column="0" FlowDirection="LeftToRight" Height="30" Text=""/>
                        <ComboBox x:Name="CmbC2CCloudDirs" Grid.Column="2" FlowDirection="LeftToRight" Height="30" Visibility="Collapsed"/>
                    </Grid>
                </StackPanel>

                <StackPanel Grid.Row="3" Orientation="Vertical" Margin="0,0,0,10">
                    <TextBlock Text="$(& $e 'c2cDestPathLabel' 'Destination Cloud Folder (leave empty for root):')" FontWeight="SemiBold" Foreground="#CBD5E1" Margin="0,0,0,4"/>
                    <TextBox x:Name="TxtC2CDstPath" FlowDirection="LeftToRight" Height="30" Text=""/>
                </StackPanel>

                <StackPanel Grid.Row="4" Orientation="Vertical" Margin="0,0,0,12">
                    <TextBlock Text="$(& $e 'c2cModeLabel' 'Transfer Mode:')" FontWeight="SemiBold" Foreground="#CBD5E1" Margin="0,0,0,4"/>
                    <ComboBox x:Name="CmbC2CMode" Height="32" SelectedIndex="0">
                        <ComboBoxItem Content="$(& $e 'c2cModeCopy' 'Copy to Destination (Keep Source Files Safe)')" Tag="Copy"/>
                        <ComboBoxItem Content="$(& $e 'c2cModeSync' 'Sync to Destination (Safe Archive on Destination)')" Tag="Sync"/>
                        <ComboBoxItem Content="$(& $e 'c2cModeMove' 'Move to Destination (Delete from Source After Transfer)')" Tag="Move"/>
                    </ComboBox>
                </StackPanel>

                <Border Grid.Row="5" Background="#0F291E" BorderBrush="#10B981" BorderThickness="1" CornerRadius="6" Padding="10,7" Margin="0,0,0,14">
                    <TextBlock Text="$(& $e 'c2cServerSideHint' 'Uses direct Cloud-to-Cloud streaming &amp; server-side copy whenever supported — zero local disk space used.')" TextWrapping="Wrap" Foreground="#4ADE80" FontSize="11.5"/>
                </Border>

                <WrapPanel Grid.Row="6" Orientation="Horizontal" HorizontalAlignment="Right">
                    <Button x:Name="BtnC2CPreview" Content="$(& $e 'restoreModalPreviewBtn' 'Preview Only')" Margin="0,2,8,2"/>
                    <Button x:Name="BtnC2CStart" Content="$(& $e 'c2cStartBtn' 'Start Cloud Transfer Now')" Background="#10B981" BorderBrush="#34D399" Foreground="#FFFFFF" FontWeight="Bold" Margin="0,2,8,2"/>
                    <Button x:Name="BtnC2CCancel" Content="$(& $e 'btnCancel' 'Cancel')" Margin="0,2,0,2"/>
                </WrapPanel>
            </Grid>
"@
        $cw = New-AlphaModalWindow -Title (L "c2cModalTitle" "Cloud-to-Cloud Transfer") -ReqWidth 610 -ReqHeight 465 -Resizable $true -BodyXaml $body
        $cbSrc = $cw.FindName("CmbC2CSrcAcc")
        $cbDst = $cw.FindName("CmbC2CDstAcc")
        $txtSrc = $cw.FindName("TxtC2CSrcPath")
        $txtDst = $cw.FindName("TxtC2CDstPath")
        $cbDirs = $cw.FindName("CmbC2CCloudDirs")
        $btnDirs = $cw.FindName("BtnC2CFetchDirs")
        $cbMode = $cw.FindName("CmbC2CMode")

        $idxAct = 0; $i = 0
        foreach ($r in $remotes) {
            $lbl = "$(Get-AccountDisplayLabel -TargetRemote $r) ($r)"
            $ci1 = New-Object System.Windows.Controls.ComboBoxItem; $ci1.Content = $lbl; $ci1.Tag = $r; $ci1.FlowDirection = "LeftToRight"; [void]$cbSrc.Items.Add($ci1)
            $ci2 = New-Object System.Windows.Controls.ComboBoxItem; $ci2.Content = $lbl; $ci2.Tag = $r; $ci2.FlowDirection = "LeftToRight"; [void]$cbDst.Items.Add($ci2)
            if ($r -eq $script:ActiveRemote) { $idxAct = $i }
            $i++
        }
        $cbSrc.SelectedIndex = $idxAct
        $cbDst.SelectedIndex = if ($idxAct -eq 0 -and $remotes.Count -gt 1) { 1 } else { 0 }

        $btnDirs.Add_Click({
            try {
                $srcRem = if ($cbSrc.SelectedItem -and $cbSrc.SelectedItem.Tag) { $cbSrc.SelectedItem.Tag.ToString() } else { $script:ActiveRemote }
                Invoke-UiPump
                $res = Invoke-RcloneCapture -Arguments "lsf $(Format-WinArg "${srcRem}:") --dirs-only --quiet" -TimeoutMs 15000
                $cbDirs.Items.Clear()
                $rootItem = New-Object System.Windows.Controls.ComboBoxItem; $rootItem.Content = "/ (Entire Account)"; $rootItem.Tag = ""; [void]$cbDirs.Items.Add($rootItem)
                if ($res.ExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($res.StdOut)) {
                    foreach ($line in ($res.StdOut -split "`r?`n")) {
                        $dName = $line.Trim().TrimEnd('/')
                        if (-not [string]::IsNullOrWhiteSpace($dName) -and $dName -ne "_CloudSync_Trash_Archive") {
                            $di = New-Object System.Windows.Controls.ComboBoxItem; $di.Content = $dName; $di.Tag = $dName; [void]$cbDirs.Items.Add($di)
                        }
                    }
                }
                $cbDirs.Visibility = "Visible"
                $cbDirs.SelectedIndex = 0
            } catch {}
        })

        $cbDirs.Add_SelectionChanged({
            if ($null -ne $cbDirs.SelectedItem -and $null -ne $cbDirs.SelectedItem.Tag) {
                $picked = $cbDirs.SelectedItem.Tag.ToString()
                $txtSrc.Text = $picked
                if ([string]::IsNullOrWhiteSpace($txtDst.Text.Trim())) { $txtDst.Text = $picked }
            }
        })

        $runC2C = {
            param([bool]$IsPreview)
            $sRem = if ($cbSrc.SelectedItem -and $cbSrc.SelectedItem.Tag) { $cbSrc.SelectedItem.Tag.ToString() } else { $remotes[0] }
            $dRem = if ($cbDst.SelectedItem -and $cbDst.SelectedItem.Tag) { $cbDst.SelectedItem.Tag.ToString() } else { $remotes[1] }
            $sPth = $txtSrc.Text.Trim()
            $dPth = $txtDst.Text.Trim()
            $tMod = if ($cbMode.SelectedItem -and $cbMode.SelectedItem.Tag) { $cbMode.SelectedItem.Tag.ToString() } else { "Copy" }
            if ($sRem -ieq $dRem -and ($sPth.Trim('/') -ieq $dPth.Trim('/'))) {
                Show-AlphaMessageBox -Message (L "c2cSameSourceDestMsg" "Source and destination cannot be identical.") -Title (L "c2cModalTitle" "Cloud-to-Cloud Transfer") -Buttons "OK" -Icon "Warning" | Out-Null
                return
            }
            $cw.Close()
            if ($IsPreview) {
                Start-CloudToCloudBatch -SourceRemote $sRem -SourcePath $sPth -DestRemote $dRem -DestPath $dPth -TransferMode $tMod -DryRun
            } else {
                Start-CloudToCloudBatch -SourceRemote $sRem -SourcePath $sPth -DestRemote $dRem -DestPath $dPth -TransferMode $tMod
            }
        }

        $cw.FindName("BtnC2CCancel").Add_Click({ $cw.Close() })
        $cw.FindName("BtnC2CPreview").Add_Click({ & $runC2C $true })
        $cw.FindName("BtnC2CStart").Add_Click({ & $runC2C $false })
        [void]$cw.ShowDialog()
    } catch { Write-StudioLog "[ERR] Cloud transfer dialog error: $($_.Exception.Message)" }
}

$BtnCloudTransfer.Add_Click({ Invoke-CloudToCloudTransferDialog })
$BtnCloudTransferSet.Add_Click({ Invoke-CloudToCloudTransferDialog })
$BtnOpenLog.Add_Click({
    try {
        if (-not (Test-Path -LiteralPath $AppLogFile)) { [System.IO.File]::WriteAllText($AppLogFile, "", (New-Object System.Text.UTF8Encoding($false))) }
        Start-Process -FilePath "notepad.exe" -ArgumentList @('"' + $AppLogFile + '"')
    } catch { Write-StudioLog -Msg "[ERR] Could not open application log: $($_.Exception.Message)" }
})
