# transmission-daemon for macOS

Builds of `transmission-daemon`, the version of [Transmission](https://transmissionbt.com)
that runs in the background and has a web page, for Macs with an Intel or Apple silicon
processor and macOS 15 or newer.

These are not official builds, and the makers of Transmission have nothing to do with them.
The source is used without changes.

## What is in an archive

| Path | Contents |
| --- | --- |
| `transmission-daemon` | The program. It needs only libraries that come with macOS. |
| `web` | The web page. Start the program with `TRANSMISSION_WEB_HOME` set to the full path of this folder. |
| `licenses` | The license texts of Transmission and the libraries in it |
| `release.txt` | The number of the release |

A release has the number of the Transmission version, such as `4.1.5`. If that version is
built again, a fourth number is added: `4.1.5.1`.

## Checking a download

`checksums.txt` has the SHA-256 checksum of every file. In the folder with the downloads:

```bash
shasum -a 256 --check --ignore-missing checksums.txt
```

The program is signed with a Developer ID certificate, but not notarized by Apple. After a
download with a browser, macOS will probably refuse to open it. A download with `curl` does
not get the mark that causes this.

## Making a release

This needs a Mac with Apple silicon and Rosetta, Xcode, a Developer ID Application
certificate, [`gh`](https://cli.github.com) signed in to GitHub, and CMake:

```bash
brew install cmake
```

Build and publish the newest stable version:

```bash
./release.sh
```

The script downloads the source, compares its checksum with the one on GitHub, and builds,
signs and packs the program for both processors. Then it unpacks each archive again and
checks the processor, libraries, minimum macOS version, signature and version, and whether
the web page loads. The results are in `build/<release>/release`, and the output of the
compiler in `build/<release>/logs`.

Then it asks whether to publish. Only after the answer `yes` does it change `version.txt`,
commit, tag and push. It uploads the files to a draft, compares their checksums on GitHub,
and makes the release public.

| Option | What it does |
| --- | --- |
| `--build-only` | Builds and checks, and publishes nothing. The repository may have changes. |
| `--rebuild` | Builds the version in `version.txt` again, with the next number |

When something fails, run the script again. If the version was already committed, it uses
that commit and tag, builds again and replaces the draft. It never changes a release that is
public. To give up an unfinished release, use `--rebuild`, which makes the next number.

If upstream adds or removes a library, the script stops. Change the list of libraries and
licenses at the top of `release.sh`.

## License and source

Transmission may be used under the GNU GPL version 2 or version 3. Every release has the
source that it was built from, `transmission-<version>.tar.xz`, which includes the source of
the libraries and the web page. The build options are in `release.sh`, at the tag of the
release.

The files in this repository are under the [MIT License](LICENSE).
