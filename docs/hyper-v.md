# Try it in a Hyper-V VM

Back to the [README](../README.md).

## Try it in a Hyper-V VM

Needs an **elevated** PowerShell (Hyper-V refuses a normal one) and about 4 GB of free memory.

```powershell
cd '<project>\tests'
.\New-TestVm.ps1 -IsoPath '<path to the LTSC .iso>'   # builds VM "w11ppi-test": 80 GB disk, TPM, boots the ISO
.\New-TestVm.ps1 -RefreshDvd                            # after editing the project: swap the files on the answer-file DVD
.\New-TestVm.ps1 -Remove                                # delete the VM and its folder (%TEMP%\w11ppi-vm, or -Root)
```

The script builds a second virtual DVD (label `LTSCSRC`) holding `autounattend.xml` and `Deploy`, written with Windows' own
IMAPI, so no ADK is needed. Setup asks only for the disk (the 80 GB one). After `-RefreshDvd`, in the VM, in an
elevated PowerShell, copy the new files and start the wizard again (one line at a time):

```powershell
$d = Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Root -ne 'C:\' -and (Test-Path (Join-Path $_.Root 'Deploy\Start-Wizard.ps1')) } | Select-Object -First 1
robocopy "$($d.Root)Deploy" C:\Deploy /E /NFL /NDL /NJH /NJS; powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File C:\Deploy\Start-Wizard.ps1
```

Take a checkpoint (`Checkpoint-VM -Name w11ppi-test -SnapshotName before-deploy`) before running the deploy to repeat it cheaply.
