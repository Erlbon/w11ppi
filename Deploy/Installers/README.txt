Installers: saved installers, and installers you supply yourself.

Tools\Save-Installers.ps1 (run on a PC with internet, before you build the stick) downloads the installers of the open-source
programs here with "winget download": one folder per program (Installers\<id>\...) and a manifest.json with version, SHA256 and
licence. The wizard then starts those programs on the "local" method and the engine installs them from the file, after checking
the SHA256 again. Run the script again to update them. See the README ("Saved installers").

A local installer of your own (manager "local" in a pack, see Deploy\Packs\README.md) also goes in this folder.

The files here are not in git (they are big and belong to their authors): only this note is.
