# Security

W11PPI is a single-author tool. It changes accounts, firewall rules, policies and scheduled tasks on the machine it
installs: read "What it does to your PC" in the README before you run it. It has been run to the end in a Hyper-V VM and on
three real installs, before the fixes of December 2026 (see "Status" in the README). It has had no independent security audit, only one review of its own
code. There is no warranty (GPL-3.0).

## Reporting a problem

- Use GitHub's private vulnerability reporting (the repository's Security tab, "Report a vulnerability") if it is shown there.
- Otherwise write to [erlbon@proton.me](mailto:erlbon@proton.me). Please do not open a public issue for a security problem.
- This is a one-person project: expect a reply in days, not hours, and no embargo process.

## What is deliberate, so not a vulnerability

- The temporary administrator `deploy-tmp` has no password, in every install (`autounattend.xml`; a password there would be
  public anyway). Windows lets an account with a blank password sign in only at the PC's own screen. When the wizard opens,
  and again when the engine starts, W11PPI also denies it network and Remote Desktop logon and makes it expire after 3 days
  (`Protect-TempAccount` in `Deploy/Common.ps1`). The engine deletes it at the end, but only when another administrator is
  ready. When none is, the expiry date is taken away, so that the PC does not lock everybody out; the account then stays, still
  without network and Remote Desktop logon, and a text on the screen says what to do. Between the end of Setup and the opening of the wizard, only Windows' own rule limits it.
- The generic product key in the answer file is Microsoft's published setup key; it only selects the edition.
- Software is installed from the internet at install time (pinget, Chocolatey, scoop), and the packages are not pinned to a
  version. Chocolatey and scoop packages are not checked against a hash. Installers saved on the stick are checked against
  their SHA256 before they run.
- A plain-text initial password can sit in an exported `Run-*.ps1` on your own stick.

Reports about anything else that lets someone gain access, lock the owner out, or leave Remote Desktop open are welcome.
