# Additional permission under GNU GPL version 3, section 7: SDR vendor libraries

open-SIGINT-station is licensed under the GNU General Public License version 3 (see
[LICENSE](LICENSE)). The copyright holders of open-SIGINT-station grant the following
additional permission.

## Definitions

A **Vendor SDR Library** is a library that:

1. is published by the manufacturer of a software-defined radio (SDR) receiver,
   or by its authorised agent, for the purpose of controlling that
   manufacturer's hardware and receiving data from it;
2. is obtained and installed separately by the user from its publisher; and
3. is not itself part of open-SIGINT-station and is never included in this repository or
   in any distribution of open-SIGINT-station.

The SDRplay API is an example of a Vendor SDR Library.

## Permission

If you modify this Program, or any covered work, by linking or combining it,
at build time or at run time, with a Vendor SDR Library (or a modified version
of that library), containing parts covered by the terms of that library's
licence, the licensors of this Program grant you additional permission to
convey the resulting work, provided that you do not include the Vendor SDR
Library itself in what you convey.

Corresponding Source for a non-source form of such a combination shall not
include the source code for the parts of the Vendor SDR Library.

## Scope

This permission applies only to code whose copyright holders have granted it,
which is the code written for open-SIGINT-station by its contributors (see
[CONTRIBUTING.md](CONTRIBUTING.md)). It does **not** extend to third-party GPL
code reused in this project, such as decoders listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md), whose authors have not
granted it. For that reason, any component that loads a Vendor SDR Library is
kept separate from third-party GPL code: see "Driver isolation" in
[CONTRIBUTING.md](CONTRIBUTING.md).

You may remove this additional permission from your copy, or from any part of
it, if you wish.

This text records a design decision; it is not legal advice.
