## [8.2.3](https://github.com/chris-yyau/busdriver/compare/v8.2.2...v8.2.3) (2027-01-02)


### Bug Fixes

* **dispatch:** run each grok review in its own private grok home ([#1228](https://github.com/chris-yyau/busdriver/issues/1228)) ([#1738](https://github.com/chris-yyau/busdriver/issues/1738)) ([70b97e5](https://github.com/chris-yyau/busdriver/commit/70b97e59abbd2be7dfcee7eb8d5b4787f13a5936)), closes [#1736](https://github.com/chris-yyau/busdriver/issues/1736) [#1740](https://github.com/chris-yyau/busdriver/issues/1740)

## [8.2.2](https://github.com/chris-yyau/busdriver/compare/v8.2.1...v8.2.2) (2027-01-02)


### Bug Fixes

* **hooks:** record cost and summary for very large transcripts ([#1739](https://github.com/chris-yyau/busdriver/issues/1739)) ([95ddd4d](https://github.com/chris-yyau/busdriver/commit/95ddd4d96d06f1cdf50863616288d48dbff03a83)), closes [#1737](https://github.com/chris-yyau/busdriver/issues/1737)

## [8.2.1](https://github.com/chris-yyau/busdriver/compare/v8.2.0...v8.2.1) (2027-01-02)


### Bug Fixes

* **ultraoracle:** refuse an input that is also an output ([#1203](https://github.com/chris-yyau/busdriver/issues/1203)) ([#1734](https://github.com/chris-yyau/busdriver/issues/1734)) ([f361f24](https://github.com/chris-yyau/busdriver/commit/f361f24334e8c9caccce254862200dd004ab2bd7))

# [8.2.0](https://github.com/chris-yyau/busdriver/compare/v8.1.18...v8.2.0) (2026-12-31)


### Features

* **hooks:** withdraw the pre-compaction summary ([#1736](https://github.com/chris-yyau/busdriver/issues/1736)) ([6b47a32](https://github.com/chris-yyau/busdriver/commit/6b47a323378a8ee725f4cc858cf51ca6fcd25e94))

## [8.1.18](https://github.com/chris-yyau/busdriver/compare/v8.1.17...v8.1.18) (2026-12-31)


### Bug Fixes

* correct skill arguments, session cost and task lists ([#1735](https://github.com/chris-yyau/busdriver/issues/1735)) ([3ef62cb](https://github.com/chris-yyau/busdriver/commit/3ef62cb60d77964f04c3f762c4506b31695a513d))

## [8.1.17](https://github.com/chris-yyau/busdriver/compare/v8.1.16...v8.1.17) (2026-12-31)


### Bug Fixes

* **gates:** treat a failed git lookup in another repo as unreadable ([#1171](https://github.com/chris-yyau/busdriver/issues/1171)) ([#1731](https://github.com/chris-yyau/busdriver/issues/1731)) ([f2b4658](https://github.com/chris-yyau/busdriver/commit/f2b4658e71c30e18f482844271ba23b7ab476778))

## [8.1.16](https://github.com/chris-yyau/busdriver/compare/v8.1.15...v8.1.16) (2026-12-31)


### Bug Fixes

* **agents:** tell pr-grinder that PR text is untrusted ([#1241](https://github.com/chris-yyau/busdriver/issues/1241)) ([#1730](https://github.com/chris-yyau/busdriver/issues/1730)) ([6e83691](https://github.com/chris-yyau/busdriver/commit/6e83691dfa914ff80472e30e429abc8e2f141103))

## [8.1.15](https://github.com/chris-yyau/busdriver/compare/v8.1.14...v8.1.15) (2026-12-31)


### Bug Fixes

* **orchestrator:** list the fast-forward gate in the session brief ([#1241](https://github.com/chris-yyau/busdriver/issues/1241)) ([#1729](https://github.com/chris-yyau/busdriver/issues/1729)) ([25225fb](https://github.com/chris-yyau/busdriver/commit/25225fbadbed8216439e7ee3d53a6d827deb559c))

## [8.1.14](https://github.com/chris-yyau/busdriver/compare/v8.1.13...v8.1.14) (2026-12-31)


### Bug Fixes

* **skills:** stop printing secrets in the scan, retire the upstream sync ([#1723](https://github.com/chris-yyau/busdriver/issues/1723)) ([0069314](https://github.com/chris-yyau/busdriver/commit/0069314da2cc0fa5d52357479a09a41a61437725))

## [8.1.13](https://github.com/chris-yyau/busdriver/compare/v8.1.12...v8.1.13) (2026-12-31)


### Bug Fixes

* **blueprint-review:** never let a quoted verdict replace the real one ([#572](https://github.com/chris-yyau/busdriver/issues/572)) ([#1722](https://github.com/chris-yyau/busdriver/issues/1722)) ([c3ec09c](https://github.com/chris-yyau/busdriver/commit/c3ec09c83c20f8849afd8a6f3ddf5f0f8f567580))

## [8.1.12](https://github.com/chris-yyau/busdriver/compare/v8.1.11...v8.1.12) (2026-12-31)


### Bug Fixes

* **imagegen:** move the dispatch block into a script ([#819](https://github.com/chris-yyau/busdriver/issues/819)) ([#1714](https://github.com/chris-yyau/busdriver/issues/1714)) ([c5148aa](https://github.com/chris-yyau/busdriver/commit/c5148aaa4f3df185b6337550571d1cde51da92c1))

## [8.1.11](https://github.com/chris-yyau/busdriver/compare/v8.1.10...v8.1.11) (2026-12-31)


### Bug Fixes

* **litmus:** list the blocking finding first when a review fails ([#1715](https://github.com/chris-yyau/busdriver/issues/1715)) ([#1717](https://github.com/chris-yyau/busdriver/issues/1717)) ([e445925](https://github.com/chris-yyau/busdriver/commit/e445925e3a49119876c2930e5db4877367ba8fc7))

## [8.1.10](https://github.com/chris-yyau/busdriver/compare/v8.1.9...v8.1.10) (2026-12-31)


### Bug Fixes

* **gates:** say that a PR opens without --head ([#1719](https://github.com/chris-yyau/busdriver/issues/1719)) ([#1720](https://github.com/chris-yyau/busdriver/issues/1720)) ([dbaa9bb](https://github.com/chris-yyau/busdriver/commit/dbaa9bbd02987baf5fad25a7144d544f3d63f3dc)), closes [#1552](https://github.com/chris-yyau/busdriver/issues/1552)

## [8.1.9](https://github.com/chris-yyau/busdriver/compare/v8.1.8...v8.1.9) (2026-12-31)


### Bug Fixes

* **zenmux:** list video and rerank as catalog capabilities ([#1713](https://github.com/chris-yyau/busdriver/issues/1713)) ([#1716](https://github.com/chris-yyau/busdriver/issues/1716)) ([f009929](https://github.com/chris-yyau/busdriver/commit/f00992985a321588e7a4e93095cb14336da4738c))

## [8.1.8](https://github.com/chris-yyau/busdriver/compare/v8.1.7...v8.1.8) (2026-12-31)


### Bug Fixes

* **litmus:** show the findings a passed review leaves ([#1710](https://github.com/chris-yyau/busdriver/issues/1710)) ([#1712](https://github.com/chris-yyau/busdriver/issues/1712)) ([49ec81d](https://github.com/chris-yyau/busdriver/commit/49ec81d62a3ed09a19cf5f11923a405d18ce8ab0))

## [8.1.7](https://github.com/chris-yyau/busdriver/compare/v8.1.6...v8.1.7) (2026-12-31)


### Bug Fixes

* **gates:** let a read-only git command in a loop past the ref-ff gate ([#1709](https://github.com/chris-yyau/busdriver/issues/1709)) ([#1711](https://github.com/chris-yyau/busdriver/issues/1711)) ([d2b3edc](https://github.com/chris-yyau/busdriver/commit/d2b3edc8b5634f626e162a4801aa1ef4d2436de2))

## [8.1.6](https://github.com/chris-yyau/busdriver/compare/v8.1.5...v8.1.6) (2026-12-31)


### Bug Fixes

* **pr-grind:** let the default merge block pass the pre-merge gate ([#1707](https://github.com/chris-yyau/busdriver/issues/1707)) ([#1708](https://github.com/chris-yyau/busdriver/issues/1708)) ([7063743](https://github.com/chris-yyau/busdriver/commit/7063743934fad88d3b6419dddcb1133dac528198))

## [8.1.5](https://github.com/chris-yyau/busdriver/compare/v8.1.4...v8.1.5) (2026-12-30)


### Bug Fixes

* **pr-grind:** run the commit script on wait-rounds and define missing worker tags ([#1698](https://github.com/chris-yyau/busdriver/issues/1698), [#1701](https://github.com/chris-yyau/busdriver/issues/1701)) ([#1702](https://github.com/chris-yyau/busdriver/issues/1702)) ([252798c](https://github.com/chris-yyau/busdriver/commit/252798cddac594e7424a74c48f7b275b4d2a4b93)), closes [#668](https://github.com/chris-yyau/busdriver/issues/668) [#668](https://github.com/chris-yyau/busdriver/issues/668)

## [8.1.4](https://github.com/chris-yyau/busdriver/compare/v8.1.3...v8.1.4) (2026-12-30)


### Bug Fixes

* **gates:** say when a skip file was rejected, and that sessions share it ([#1297](https://github.com/chris-yyau/busdriver/issues/1297)) ([#1699](https://github.com/chris-yyau/busdriver/issues/1699)) ([3d3a847](https://github.com/chris-yyau/busdriver/commit/3d3a8473aeb118f2137d6841b4396c34b507ceab))

## [8.1.3](https://github.com/chris-yyau/busdriver/compare/v8.1.2...v8.1.3) (2026-12-30)


### Bug Fixes

* **litmus:** size PR metrics against the base the review used ([#1677](https://github.com/chris-yyau/busdriver/issues/1677)) ([#1691](https://github.com/chris-yyau/busdriver/issues/1691)) ([d85d0fe](https://github.com/chris-yyau/busdriver/commit/d85d0fe713af67ac47ab55bc96c3eb971477f6ec))

## [8.1.2](https://github.com/chris-yyau/busdriver/compare/v8.1.1...v8.1.2) (2026-12-30)


### Performance Improvements

* **skills:** keep the pr-grind page whole after a compaction ([#1316](https://github.com/chris-yyau/busdriver/issues/1316)) ([#1697](https://github.com/chris-yyau/busdriver/issues/1697)) ([90c2b86](https://github.com/chris-yyau/busdriver/commit/90c2b86bcf91e766b9b524541acbe25231a42233))

## [8.1.1](https://github.com/chris-yyau/busdriver/compare/v8.1.0...v8.1.1) (2026-12-30)


### Bug Fixes

* **scripts:** run agent-written trace and load scripts with a time and process limit ([#1682](https://github.com/chris-yyau/busdriver/issues/1682)) ([#1694](https://github.com/chris-yyau/busdriver/issues/1694)) ([deb93dc](https://github.com/chris-yyau/busdriver/commit/deb93dcfb03e68a99570ca2719f0858e7c096403))

# [8.1.0](https://github.com/chris-yyau/busdriver/compare/v8.0.9...v8.1.0) (2026-12-30)


### Features

* **hooks:** tell a resumed session that the machine restarted ([#1681](https://github.com/chris-yyau/busdriver/issues/1681)) ([#1690](https://github.com/chris-yyau/busdriver/issues/1690)) ([f509a16](https://github.com/chris-yyau/busdriver/commit/f509a1612d11886d145a338d1d0a45b1b0c8dced))

## [8.0.9](https://github.com/chris-yyau/busdriver/compare/v8.0.8...v8.0.9) (2026-12-30)


### Bug Fixes

* **refine-notes:** keep distilled rules out of common/ ([#1685](https://github.com/chris-yyau/busdriver/issues/1685)) ([#1689](https://github.com/chris-yyau/busdriver/issues/1689)) ([5c784e8](https://github.com/chris-yyau/busdriver/commit/5c784e8795f1096c992a28032b603319a6da8eb2))

## [8.0.8](https://github.com/chris-yyau/busdriver/compare/v8.0.7...v8.0.8) (2026-12-30)


### Performance Improvements

* **skills:** make litmus and blueprint-review one page each ([#1316](https://github.com/chris-yyau/busdriver/issues/1316)) ([#1678](https://github.com/chris-yyau/busdriver/issues/1678)) ([e7b3d3c](https://github.com/chris-yyau/busdriver/commit/e7b3d3cd25ae29f954d1466e52f9e21a5e9017be))

## [8.0.7](https://github.com/chris-yyau/busdriver/compare/v8.0.6...v8.0.7) (2026-12-30)


### Bug Fixes

* **litmus:** let init reuse a loop that stopped on size ([#1683](https://github.com/chris-yyau/busdriver/issues/1683)) ([#1688](https://github.com/chris-yyau/busdriver/issues/1688)) ([948be4f](https://github.com/chris-yyau/busdriver/commit/948be4f0dffcf56f6aacefdea241a5471c1d401e))

## [8.0.6](https://github.com/chris-yyau/busdriver/compare/v8.0.5...v8.0.6) (2026-12-30)


### Bug Fixes

* **pr-grind:** withdraw an earlier clean marker when a grind starts ([#1670](https://github.com/chris-yyau/busdriver/issues/1670)) ([#1676](https://github.com/chris-yyau/busdriver/issues/1676)) ([494630d](https://github.com/chris-yyau/busdriver/commit/494630dc714e626b439b82f1321b09c788b25fb6))

## [8.0.5](https://github.com/chris-yyau/busdriver/compare/v8.0.4...v8.0.5) (2026-12-30)


### Bug Fixes

* **hooks:** accept names that start with two dots inside the root ([#1651](https://github.com/chris-yyau/busdriver/issues/1651)) ([#1686](https://github.com/chris-yyau/busdriver/issues/1686)) ([b52a26f](https://github.com/chris-yyau/busdriver/commit/b52a26fe2a8c87df523919612aef31cc2ac890cf))

## [8.0.4](https://github.com/chris-yyau/busdriver/compare/v8.0.3...v8.0.4) (2026-12-30)


### Bug Fixes

* **reflect:** put lessons where sessions load them ([#1680](https://github.com/chris-yyau/busdriver/issues/1680)) ([3cf6091](https://github.com/chris-yyau/busdriver/commit/3cf6091c8d380d9c106bb3409ce216c62eae0f10))

## [8.0.3](https://github.com/chris-yyau/busdriver/compare/v8.0.2...v8.0.3) (2026-12-30)


### Bug Fixes

* **gates:** say where design-clear looked, and how to remove a skip file ([#644](https://github.com/chris-yyau/busdriver/issues/644), [#516](https://github.com/chris-yyau/busdriver/issues/516)) ([#1684](https://github.com/chris-yyau/busdriver/issues/1684)) ([5cb2112](https://github.com/chris-yyau/busdriver/commit/5cb21124547bc9f9df3c52abba9eb9fa8bb8ab24))

## [8.0.2](https://github.com/chris-yyau/busdriver/compare/v8.0.1...v8.0.2) (2026-12-30)


### Bug Fixes

* **gates:** read the PR base by its full ref name ([#1625](https://github.com/chris-yyau/busdriver/issues/1625)) ([#1668](https://github.com/chris-yyau/busdriver/issues/1668)) ([e1a065a](https://github.com/chris-yyau/busdriver/commit/e1a065ad83bf0051429bde65b7f3f00f18207771))

## [8.0.1](https://github.com/chris-yyau/busdriver/compare/v8.0.0...v8.0.1) (2026-12-29)


### Performance Improvements

* **gates:** list ignored design docs without walking node_modules ([#1314](https://github.com/chris-yyau/busdriver/issues/1314)) ([#1665](https://github.com/chris-yyau/busdriver/issues/1665)) ([4783c6e](https://github.com/chris-yyau/busdriver/commit/4783c6e74125178071a97a89ed364f8c1767376b))

# [8.0.0](https://github.com/chris-yyau/busdriver/compare/v7.3.8...v8.0.0) (2026-12-29)


* feat(pr-grind)!: withdraw the advisory stale-ack release (ADR 0077) ([#1666](https://github.com/chris-yyau/busdriver/issues/1666)) ([f3cadbe](https://github.com/chris-yyau/busdriver/commit/f3cadbe94ef7f640d2b4ec3e82f5463a2069eeed)), closes [#1183](https://github.com/chris-yyau/busdriver/issues/1183) [#1183](https://github.com/chris-yyau/busdriver/issues/1183) [#1208](https://github.com/chris-yyau/busdriver/issues/1208) [#1209](https://github.com/chris-yyau/busdriver/issues/1209)


### BREAKING CHANGES

* .claude/pr-grind-advisory-downgrade.local no longer does
anything. A Codex review still stale at --max-wait always stops pr-grind for
the operator.

## [7.3.8](https://github.com/chris-yyau/busdriver/compare/v7.3.7...v7.3.8) (2026-12-29)


### Bug Fixes

* **gates:** write no state when git commit runs inside .git ([#1273](https://github.com/chris-yyau/busdriver/issues/1273)) ([#1662](https://github.com/chris-yyau/busdriver/issues/1662)) ([3dcc3dd](https://github.com/chris-yyau/busdriver/commit/3dcc3dde27ab8710786a7ef8e8c6d333803c02bd))

## [7.3.7](https://github.com/chris-yyau/busdriver/compare/v7.3.6...v7.3.7) (2026-12-29)


### Bug Fixes

* **gates:** keep a protected branch guarded when a tag shares its name ([#1654](https://github.com/chris-yyau/busdriver/issues/1654)) ([#1660](https://github.com/chris-yyau/busdriver/issues/1660)) ([1abe4cd](https://github.com/chris-yyau/busdriver/commit/1abe4cd6b72f815512265678dc0527831987ac0d))

## [7.3.6](https://github.com/chris-yyau/busdriver/compare/v7.3.5...v7.3.6) (2026-12-29)


### Bug Fixes

* **gates:** read a short gh flag's `=` value the way gh does ([#1655](https://github.com/chris-yyau/busdriver/issues/1655), [#1657](https://github.com/chris-yyau/busdriver/issues/1657)) ([#1658](https://github.com/chris-yyau/busdriver/issues/1658)) ([5f15bf5](https://github.com/chris-yyau/busdriver/commit/5f15bf53f3fdb63030226239a897ba561006834e))

## [7.3.5](https://github.com/chris-yyau/busdriver/compare/v7.3.4...v7.3.5) (2026-12-29)


### Bug Fixes

* **pr-grind:** let the design gate read the worker's Step 6.5 ([#1294](https://github.com/chris-yyau/busdriver/issues/1294)) ([#1659](https://github.com/chris-yyau/busdriver/issues/1659)) ([2a65cc1](https://github.com/chris-yyau/busdriver/commit/2a65cc14557a2e5671dcff795ce31237dddaac6e)), closes [#1064](https://github.com/chris-yyau/busdriver/issues/1064)

## [7.3.4](https://github.com/chris-yyau/busdriver/compare/v7.3.3...v7.3.4) (2026-12-29)


### Bug Fixes

* **litmus:** key the PR review count by the full branch ref ([#1333](https://github.com/chris-yyau/busdriver/issues/1333)) ([#1656](https://github.com/chris-yyau/busdriver/issues/1656)) ([cf0e00c](https://github.com/chris-yyau/busdriver/commit/cf0e00c7de08cca28b9405d4b8f136cd3ed4c2bf)), closes [#1342](https://github.com/chris-yyau/busdriver/issues/1342) [#1341](https://github.com/chris-yyau/busdriver/issues/1341)

## [7.3.3](https://github.com/chris-yyau/busdriver/compare/v7.3.2...v7.3.3) (2026-12-28)


### Performance Improvements

* **gates:** skip the redirect parser when a command names no document ([#1314](https://github.com/chris-yyau/busdriver/issues/1314)) ([#1653](https://github.com/chris-yyau/busdriver/issues/1653)) ([546e12a](https://github.com/chris-yyau/busdriver/commit/546e12ab5385e90cca293d952d0a93490a5bba3a))

## [7.3.2](https://github.com/chris-yyau/busdriver/compare/v7.3.1...v7.3.2) (2026-12-28)


### Performance Improvements

* **gates:** run the design effect check from python's cache ([#1314](https://github.com/chris-yyau/busdriver/issues/1314)) ([#1650](https://github.com/chris-yyau/busdriver/issues/1650)) ([dc1bf7e](https://github.com/chris-yyau/busdriver/commit/dc1bf7efb54ac442e50bc5951a7ebad5d513db09))

## [7.3.1](https://github.com/chris-yyau/busdriver/compare/v7.3.0...v7.3.1) (2026-12-28)


### Bug Fixes

* **hooks:** format only with an installed formatter in the session's project ([#1649](https://github.com/chris-yyau/busdriver/issues/1649)) ([f3e6d6f](https://github.com/chris-yyau/busdriver/commit/f3e6d6f111fa5ecac4d4fe0ea66e208c9327d653))

# [7.3.0](https://github.com/chris-yyau/busdriver/compare/v7.2.1...v7.3.0) (2026-12-28)


### Features

* **pr-grind:** update a branch that is behind its base ([#1559](https://github.com/chris-yyau/busdriver/issues/1559)) ([#1646](https://github.com/chris-yyau/busdriver/issues/1646)) ([f7ceb79](https://github.com/chris-yyau/busdriver/commit/f7ceb7910867639000df193fab70c5aa9c99385a))

## [7.2.1](https://github.com/chris-yyau/busdriver/compare/v7.2.0...v7.2.1) (2026-12-28)


### Performance Improvements

* **gates:** find a design document's path in the classifier's process ([#1314](https://github.com/chris-yyau/busdriver/issues/1314)) ([#1648](https://github.com/chris-yyau/busdriver/issues/1648)) ([8aa90e1](https://github.com/chris-yyau/busdriver/commit/8aa90e1a7f60955ead1e7e0211e8aa959ad8bae4))

# [7.2.0](https://github.com/chris-yyau/busdriver/compare/v7.1.12...v7.2.0) (2026-12-28)


### Features

* **dispatch-cli:** log a sha256 of the saved output ([#1420](https://github.com/chris-yyau/busdriver/issues/1420)) ([#1645](https://github.com/chris-yyau/busdriver/issues/1645)) ([0a07794](https://github.com/chris-yyau/busdriver/commit/0a07794f173a9531be4bf8a76d8ee94dfa70e394))

## [7.1.12](https://github.com/chris-yyau/busdriver/compare/v7.1.11...v7.1.12) (2026-12-28)


### Performance Improvements

* **gates:** find the write's directory in the classifier's process ([#1647](https://github.com/chris-yyau/busdriver/issues/1647)) ([94b2b4e](https://github.com/chris-yyau/busdriver/commit/94b2b4ed4e13bbb202813b24412603b8fdc34250)), closes [#1314](https://github.com/chris-yyau/busdriver/issues/1314) [#1314](https://github.com/chris-yyau/busdriver/issues/1314) [#1314](https://github.com/chris-yyau/busdriver/issues/1314) [#1314](https://github.com/chris-yyau/busdriver/issues/1314)

## [7.1.11](https://github.com/chris-yyau/busdriver/compare/v7.1.10...v7.1.11) (2026-12-28)


### Performance Improvements

* **gates:** run the marker classifier from cached bytecode ([#1314](https://github.com/chris-yyau/busdriver/issues/1314)) ([#1643](https://github.com/chris-yyau/busdriver/issues/1643)) ([57274b9](https://github.com/chris-yyau/busdriver/commit/57274b9831e9b3985adae921fdb551d49f19b3ab))

## [7.1.10](https://github.com/chris-yyau/busdriver/compare/v7.1.9...v7.1.10) (2026-12-28)


### Bug Fixes

* **litmus:** keep review metrics when a worktree is removed ([#1639](https://github.com/chris-yyau/busdriver/issues/1639)) ([bb37646](https://github.com/chris-yyau/busdriver/commit/bb3764690fc6f786099565886d36228dda79b51b)), closes [#1633](https://github.com/chris-yyau/busdriver/issues/1633) [#1633](https://github.com/chris-yyau/busdriver/issues/1633)

## [7.1.9](https://github.com/chris-yyau/busdriver/compare/v7.1.8...v7.1.9) (2026-12-28)


### Bug Fixes

* **gates:** read a quoted > as text while a design review is pending ([#1631](https://github.com/chris-yyau/busdriver/issues/1631)) ([#1641](https://github.com/chris-yyau/busdriver/issues/1641)) ([1f67b1c](https://github.com/chris-yyau/busdriver/commit/1f67b1cdb7b12926d7cf0bf6ec12492d6904ce78))

## [7.1.8](https://github.com/chris-yyau/busdriver/compare/v7.1.7...v7.1.8) (2026-12-27)


### Bug Fixes

* **gates:** let everyday read-only git options through a pending design review ([#1630](https://github.com/chris-yyau/busdriver/issues/1630)) ([#1634](https://github.com/chris-yyau/busdriver/issues/1634)) ([b26dae6](https://github.com/chris-yyau/busdriver/commit/b26dae621d84575992dc7bb8d586a33dd106dc91))

## [7.1.7](https://github.com/chris-yyau/busdriver/compare/v7.1.6...v7.1.7) (2026-12-27)


### Bug Fixes

* **gates:** let ordinary wildcards past the review-helper guard ([#1632](https://github.com/chris-yyau/busdriver/issues/1632)) ([#1636](https://github.com/chris-yyau/busdriver/issues/1636)) ([847bfd7](https://github.com/chris-yyau/busdriver/commit/847bfd7cbd2d4dc90b1768fd51ba9c22c2c4f81f))

## [7.1.6](https://github.com/chris-yyau/busdriver/compare/v7.1.5...v7.1.6) (2026-12-27)


### Bug Fixes

* **gates:** review a ~/.claude repository like any other ([#1623](https://github.com/chris-yyau/busdriver/issues/1623)) ([#1637](https://github.com/chris-yyau/busdriver/issues/1637)) ([30dc2ed](https://github.com/chris-yyau/busdriver/commit/30dc2ed90216de5391dc0cadf33aabc3ebb83974)), closes [#1492](https://github.com/chris-yyau/busdriver/issues/1492)

## [7.1.5](https://github.com/chris-yyau/busdriver/compare/v7.1.4...v7.1.5) (2026-12-27)


### Performance Improvements

* **gates:** end careful-guard before python when its words are absent ([#1314](https://github.com/chris-yyau/busdriver/issues/1314)) ([#1627](https://github.com/chris-yyau/busdriver/issues/1627)) ([e10a0a2](https://github.com/chris-yyau/busdriver/commit/e10a0a2d6a1112fc3e55045957c7e21ce3811f5b))

## [7.1.4](https://github.com/chris-yyau/busdriver/compare/v7.1.3...v7.1.4) (2026-12-27)


### Bug Fixes

* **gates:** list a ~/.claude PR's files from the remote base ([#1492](https://github.com/chris-yyau/busdriver/issues/1492)) ([#1624](https://github.com/chris-yyau/busdriver/issues/1624)) ([0e7f7b4](https://github.com/chris-yyau/busdriver/commit/0e7f7b4f747a4991b8210819bb83f52eaa4e8756))

## [7.1.3](https://github.com/chris-yyau/busdriver/compare/v7.1.2...v7.1.3) (2026-12-27)


### Bug Fixes

* **litmus:** ask for all findings in one review, not three per round ([#1629](https://github.com/chris-yyau/busdriver/issues/1629)) ([d5b4f5a](https://github.com/chris-yyau/busdriver/commit/d5b4f5a65a6ccefef6386f7b2cec321795b1026a))

## [7.1.2](https://github.com/chris-yyau/busdriver/compare/v7.1.1...v7.1.2) (2026-12-27)


### Bug Fixes

* **gates:** stop the merge hook leaving .claude where the shell stands ([#1273](https://github.com/chris-yyau/busdriver/issues/1273)) ([#1628](https://github.com/chris-yyau/busdriver/issues/1628)) ([b27c1c8](https://github.com/chris-yyau/busdriver/commit/b27c1c830386bf5ed6b3b444c2660b98c10216f3))

## [7.1.1](https://github.com/chris-yyau/busdriver/compare/v7.1.0...v7.1.1) (2026-12-27)


### Bug Fixes

* **pr-grind:** let one check wait cover a full CI run ([#1280](https://github.com/chris-yyau/busdriver/issues/1280)) ([#1621](https://github.com/chris-yyau/busdriver/issues/1621)) ([9b8e04e](https://github.com/chris-yyau/busdriver/commit/9b8e04e918ff817ad4358904c8288cd47ae5072e))

# [7.1.0](https://github.com/chris-yyau/busdriver/compare/v7.0.5...v7.1.0) (2026-12-27)


### Features

* **gates:** report commits that git merge, pull, cherry-pick and revert make ([#622](https://github.com/chris-yyau/busdriver/issues/622)) ([#1622](https://github.com/chris-yyau/busdriver/issues/1622)) ([a52c009](https://github.com/chris-yyau/busdriver/commit/a52c00958bb4a08f3048e4c8930ccb482b2dc96c))

## [7.0.5](https://github.com/chris-yyau/busdriver/compare/v7.0.4...v7.0.5) (2026-12-27)


### Performance Improvements

* **gates:** start python once in careful-guard ([#1314](https://github.com/chris-yyau/busdriver/issues/1314)) ([#1619](https://github.com/chris-yyau/busdriver/issues/1619)) ([f7faef9](https://github.com/chris-yyau/busdriver/commit/f7faef99c53cc78beaba24e3ef74a2b786039b75))

## [7.0.4](https://github.com/chris-yyau/busdriver/compare/v7.0.3...v7.0.4) (2026-12-27)


### Bug Fixes

* **hooks:** remove the MCP failure handler that never ran ([#1318](https://github.com/chris-yyau/busdriver/issues/1318)) ([#1618](https://github.com/chris-yyau/busdriver/issues/1618)) ([c6e8b40](https://github.com/chris-yyau/busdriver/commit/c6e8b40475f1ca57fa970e0513f2284f52577974))

## [7.0.3](https://github.com/chris-yyau/busdriver/compare/v7.0.2...v7.0.3) (2026-12-27)


### Bug Fixes

* **gates:** read git and gh behind everyday runners and flock -c ([#1584](https://github.com/chris-yyau/busdriver/issues/1584)) ([#1617](https://github.com/chris-yyau/busdriver/issues/1617)) ([4d15eb7](https://github.com/chris-yyau/busdriver/commit/4d15eb7d4bea8a05b9ea2beac94d59731c1a24fb)), closes [#1592](https://github.com/chris-yyau/busdriver/issues/1592)

## [7.0.2](https://github.com/chris-yyau/busdriver/compare/v7.0.1...v7.0.2) (2026-12-27)


### Bug Fixes

* **gates:** end a quoted here-document below a backslash as the shell does ([#1604](https://github.com/chris-yyau/busdriver/issues/1604)) ([#1616](https://github.com/chris-yyau/busdriver/issues/1616)) ([c10c5da](https://github.com/chris-yyau/busdriver/commit/c10c5da2649ef4ec9ba6d54ea52a64ec8d3fc1d8))

## [7.0.1](https://github.com/chris-yyau/busdriver/compare/v7.0.0...v7.0.1) (2026-12-27)


### Performance Improvements

* **gates:** skip the ref-ff parser when git cannot be named ([#1314](https://github.com/chris-yyau/busdriver/issues/1314)) ([#1615](https://github.com/chris-yyau/busdriver/issues/1615)) ([286bb9a](https://github.com/chris-yyau/busdriver/commit/286bb9af96d66293ea536baa22e0ebcd8917973b)), closes [#1508](https://github.com/chris-yyau/busdriver/issues/1508) [#1513](https://github.com/chris-yyau/busdriver/issues/1513)

# [7.0.0](https://github.com/chris-yyau/busdriver/compare/v6.5.57...v7.0.0) (2026-12-26)


* feat!: move UltraOracle from Chrome to ego lite ([#1610](https://github.com/chris-yyau/busdriver/issues/1610)) ([#1612](https://github.com/chris-yyau/busdriver/issues/1612)) ([9d0e554](https://github.com/chris-yyau/busdriver/commit/9d0e554b77baff212b37f7342310d36db039d082))


### BREAKING CHANGES

* a consult needs ego lite 0.6.5 or later, signed in to ChatGPT
with Pro selected and an English UI. Without it the token is skipped:unavailable.

Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>

## [6.5.57](https://github.com/chris-yyau/busdriver/compare/v6.5.56...v6.5.57) (2026-12-25)


### Bug Fixes

* **hooks:** remove the spent PR review marker on real payloads ([#1608](https://github.com/chris-yyau/busdriver/issues/1608)) ([#1609](https://github.com/chris-yyau/busdriver/issues/1609)) ([7222530](https://github.com/chris-yyau/busdriver/commit/72225300e8bb7eff826bdb39019d09ef89d49367))

## [6.5.56](https://github.com/chris-yyau/busdriver/compare/v6.5.55...v6.5.56) (2026-12-25)


### Bug Fixes

* **gates:** find a commit in a here-document that reaches a shell another way ([#1529](https://github.com/chris-yyau/busdriver/issues/1529)) ([#1600](https://github.com/chris-yyau/busdriver/issues/1600)) ([285962d](https://github.com/chris-yyau/busdriver/commit/285962d415f5010fa38dae6a65f5585483939900))

## [6.5.55](https://github.com/chris-yyau/busdriver/compare/v6.5.54...v6.5.55) (2026-12-25)


### Bug Fixes

* **gates:** block a PR base the review did not cover ([#1535](https://github.com/chris-yyau/busdriver/issues/1535)) ([#1607](https://github.com/chris-yyau/busdriver/issues/1607)) ([b77a06f](https://github.com/chris-yyau/busdriver/commit/b77a06fb0977704d49dbfc547cc257263d95ad5e)), closes [.#merge-base](https://github.com/./issues/merge-base) [#1606](https://github.com/chris-yyau/busdriver/issues/1606)

## [6.5.54](https://github.com/chris-yyau/busdriver/compare/v6.5.53...v6.5.54) (2026-12-25)


### Performance Improvements

* **gates:** end five shell gates in the wrapper when their words are absent ([#1314](https://github.com/chris-yyau/busdriver/issues/1314)) ([#1601](https://github.com/chris-yyau/busdriver/issues/1601)) ([8d6b9e1](https://github.com/chris-yyau/busdriver/commit/8d6b9e1fb899b7545002c15df7784ae6a1667c82))

## [6.5.53](https://github.com/chris-yyau/busdriver/compare/v6.5.52...v6.5.53) (2026-12-24)


### Bug Fixes

* **gates:** read a command that ends in an escaped blank ([#1598](https://github.com/chris-yyau/busdriver/issues/1598)) ([#1599](https://github.com/chris-yyau/busdriver/issues/1599)) ([6e8344d](https://github.com/chris-yyau/busdriver/commit/6e8344dcc7e5a75e90dd711c21ad49c77d476f05))

## [6.5.52](https://github.com/chris-yyau/busdriver/compare/v6.5.51...v6.5.52) (2026-12-24)


### Performance Improvements

* **gates:** read each segment of a nested command once ([#1594](https://github.com/chris-yyau/busdriver/issues/1594)) ([#1597](https://github.com/chris-yyau/busdriver/issues/1597)) ([515d455](https://github.com/chris-yyau/busdriver/commit/515d455b32c9dcaef96342bb4267cef962bb8924)), closes [#1467](https://github.com/chris-yyau/busdriver/issues/1467)

## [6.5.51](https://github.com/chris-yyau/busdriver/compare/v6.5.50...v6.5.51) (2026-12-24)


### Performance Improvements

* **hooks:** ask git fewer questions around each Bash call ([#1314](https://github.com/chris-yyau/busdriver/issues/1314)) ([#1596](https://github.com/chris-yyau/busdriver/issues/1596)) ([6230549](https://github.com/chris-yyau/busdriver/commit/6230549ef2d7e9b02bfc4cfeb22b5ea8be78ace4))

## [6.5.50](https://github.com/chris-yyau/busdriver/compare/v6.5.49...v6.5.50) (2026-12-24)


### Bug Fixes

* **gates:** stop refusing re-cased commands for their env word count ([#1358](https://github.com/chris-yyau/busdriver/issues/1358)) ([#1590](https://github.com/chris-yyau/busdriver/issues/1590)) ([80f9622](https://github.com/chris-yyau/busdriver/commit/80f962273f0abb2bb27db0988e66fc09dbd7ec99)), closes [#1351](https://github.com/chris-yyau/busdriver/issues/1351)

## [6.5.49](https://github.com/chris-yyau/busdriver/compare/v6.5.48...v6.5.49) (2026-12-24)


### Performance Improvements

* **hooks:** start no parser after calls that need none ([#1314](https://github.com/chris-yyau/busdriver/issues/1314)) ([#1593](https://github.com/chris-yyau/busdriver/issues/1593)) ([aa7a6d0](https://github.com/chris-yyau/busdriver/commit/aa7a6d0c7374f5205542d4d654e24521c87985c9))

## [6.5.48](https://github.com/chris-yyau/busdriver/compare/v6.5.47...v6.5.48) (2026-12-24)


### Bug Fixes

* **gates:** refuse a commit or PR whose launcher may change directory ([#1381](https://github.com/chris-yyau/busdriver/issues/1381)) ([#1589](https://github.com/chris-yyau/busdriver/issues/1589)) ([3471056](https://github.com/chris-yyau/busdriver/commit/34710569863815183d839b5fe73532202262190a))

## [6.5.47](https://github.com/chris-yyau/busdriver/compare/v6.5.46...v6.5.47) (2026-12-24)


### Bug Fixes

* **gates:** read past a here-document that ends in a closed $(…) span ([#1547](https://github.com/chris-yyau/busdriver/issues/1547)) ([#1585](https://github.com/chris-yyau/busdriver/issues/1585)) ([e7d3408](https://github.com/chris-yyau/busdriver/commit/e7d34084c6c9c5a27ef75591a5e1925f3f952824)), closes [#1576](https://github.com/chris-yyau/busdriver/issues/1576) [#1576](https://github.com/chris-yyau/busdriver/issues/1576)

## [6.5.46](https://github.com/chris-yyau/busdriver/compare/v6.5.45...v6.5.46) (2026-12-23)


### Bug Fixes

* **ack-ledger:** accept Codex clean receipts without the last footer line ([#1580](https://github.com/chris-yyau/busdriver/issues/1580)) ([#1582](https://github.com/chris-yyau/busdriver/issues/1582)) ([7697d76](https://github.com/chris-yyau/busdriver/commit/7697d76043759220fccc0e1bb3dbc2fa87791f83))

## [6.5.45](https://github.com/chris-yyau/busdriver/compare/v6.5.44...v6.5.45) (2026-12-23)


### Bug Fixes

* **gates:** read git and gh behind setpriv, xvfb-run and four more launchers ([#1574](https://github.com/chris-yyau/busdriver/issues/1574)) ([#1583](https://github.com/chris-yyau/busdriver/issues/1583)) ([0632cb0](https://github.com/chris-yyau/busdriver/commit/0632cb0d5464e741923c06bc4efbc50d1048dbc7)), closes [#1544](https://github.com/chris-yyau/busdriver/issues/1544)

## [6.5.44](https://github.com/chris-yyau/busdriver/compare/v6.5.43...v6.5.44) (2026-12-23)


### Bug Fixes

* **hooks:** read MCP probe config only from the operator's home (CHR-114) ([#1581](https://github.com/chris-yyau/busdriver/issues/1581)) ([e892fea](https://github.com/chris-yyau/busdriver/commit/e892feaed026e8d7347124390c4ac458994362cc)), closes [#351](https://github.com/chris-yyau/busdriver/issues/351)

## [6.5.43](https://github.com/chris-yyau/busdriver/compare/v6.5.42...v6.5.43) (2026-12-23)


### Bug Fixes

* **gates:** read git and gh behind gtimeout, caffeinate, chronic, unbuffer and arch ([#1544](https://github.com/chris-yyau/busdriver/issues/1544)) ([#1577](https://github.com/chris-yyau/busdriver/issues/1577)) ([2712a0e](https://github.com/chris-yyau/busdriver/commit/2712a0ef7b7377161939dd91e87352948d61e4bd))

## [6.5.42](https://github.com/chris-yyau/busdriver/compare/v6.5.41...v6.5.42) (2026-12-23)


### Bug Fixes

* **gate:** read eight more launchers in the pre-implementation gate (CHR-106) ([#1575](https://github.com/chris-yyau/busdriver/issues/1575)) ([66ba332](https://github.com/chris-yyau/busdriver/commit/66ba332ea1263f96fc3e2888e855559af57a11aa))

## [6.5.41](https://github.com/chris-yyau/busdriver/compare/v6.5.40...v6.5.41) (2026-12-23)


### Bug Fixes

* **gates:** read an operand wrapper after an unknown launcher flag ([#1567](https://github.com/chris-yyau/busdriver/issues/1567)) ([#1571](https://github.com/chris-yyau/busdriver/issues/1571)) ([45b8637](https://github.com/chris-yyau/busdriver/commit/45b8637cc747ba80c8b8a7c686f03e0de504a6f1)), closes [#1562](https://github.com/chris-yyau/busdriver/issues/1562)

## [6.5.40](https://github.com/chris-yyau/busdriver/compare/v6.5.39...v6.5.40) (2026-12-23)


### Bug Fixes

* **gates:** check the branch gh pr create names with --head ([#1525](https://github.com/chris-yyau/busdriver/issues/1525)) ([#1554](https://github.com/chris-yyau/busdriver/issues/1554)) ([f304523](https://github.com/chris-yyau/busdriver/commit/f3045238afa73fccacde70d11a4bf1fd5b1fab39)), closes [#1551](https://github.com/chris-yyau/busdriver/issues/1551)

## [6.5.39](https://github.com/chris-yyau/busdriver/compare/v6.5.38...v6.5.39) (2026-12-23)


### Bug Fixes

* **gates:** block the call when a fail-closed PreToolUse gate cannot answer ([#1468](https://github.com/chris-yyau/busdriver/issues/1468)) ([5c60e2a](https://github.com/chris-yyau/busdriver/commit/5c60e2a1737451e521de418a0b7fb87a25806e04)), closes [#1317](https://github.com/chris-yyau/busdriver/issues/1317)

## [6.5.38](https://github.com/chris-yyau/busdriver/compare/v6.5.37...v6.5.38) (2026-12-22)


### Bug Fixes

* **gates:** read an operand wrapper after a launcher flag that takes no value ([#1562](https://github.com/chris-yyau/busdriver/issues/1562)) ([#1566](https://github.com/chris-yyau/busdriver/issues/1566)) ([ffab81a](https://github.com/chris-yyau/busdriver/commit/ffab81aaf06926ee032a013c278d5fa79eb37407)), closes [#1376](https://github.com/chris-yyau/busdriver/issues/1376)

## [6.5.37](https://github.com/chris-yyau/busdriver/compare/v6.5.36...v6.5.37) (2026-12-22)


### Bug Fixes

* **pr-grind:** let bash 3.2 parse the ack re-query ([#1565](https://github.com/chris-yyau/busdriver/issues/1565)) ([#1568](https://github.com/chris-yyau/busdriver/issues/1568)) ([628f4e8](https://github.com/chris-yyau/busdriver/commit/628f4e833aa675bcf343e3ad4b0fb708e43bc649))

## [6.5.36](https://github.com/chris-yyau/busdriver/compare/v6.5.35...v6.5.36) (2026-12-22)


### Bug Fixes

* **gates:** read a program past the backslash its shell drops ([#1532](https://github.com/chris-yyau/busdriver/issues/1532)) ([#1563](https://github.com/chris-yyau/busdriver/issues/1563)) ([49abac2](https://github.com/chris-yyau/busdriver/commit/49abac2465e296cf49ebc20ec3d56e82d4df9720))

## [6.5.35](https://github.com/chris-yyau/busdriver/compare/v6.5.34...v6.5.35) (2026-12-22)


### Bug Fixes

* **gates:** read a re-cased interpreter after a lockfile named like one ([#1306](https://github.com/chris-yyau/busdriver/issues/1306)) ([#1561](https://github.com/chris-yyau/busdriver/issues/1561)) ([e042ce6](https://github.com/chris-yyau/busdriver/commit/e042ce652711b38e690e1355fa3bd0a00402d7a8)), closes [#641](https://github.com/chris-yyau/busdriver/issues/641)

## [6.5.34](https://github.com/chris-yyau/busdriver/compare/v6.5.33...v6.5.34) (2026-12-22)


### Bug Fixes

* **gates:** read a command in a redirection target in a here-document for a shell ([#1479](https://github.com/chris-yyau/busdriver/issues/1479)) ([#1560](https://github.com/chris-yyau/busdriver/issues/1560)) ([04d0faa](https://github.com/chris-yyau/busdriver/commit/04d0faa19784643092d2bca841dc664b53f92f47))

## [6.5.33](https://github.com/chris-yyau/busdriver/compare/v6.5.32...v6.5.33) (2026-12-22)


### Bug Fixes

* **gates:** read past an unquoted substitution that may expand to nothing ([#1524](https://github.com/chris-yyau/busdriver/issues/1524)) ([#1556](https://github.com/chris-yyau/busdriver/issues/1556)) ([b5294a5](https://github.com/chris-yyau/busdriver/commit/b5294a541bf9294e27d80bb2b9fffeb7e12df50d)), closes [#1251](https://github.com/chris-yyau/busdriver/issues/1251) [#1251](https://github.com/chris-yyau/busdriver/issues/1251)

## [6.5.32](https://github.com/chris-yyau/busdriver/compare/v6.5.31...v6.5.32) (2026-12-22)


### Bug Fixes

* **gates:** treat gh pr new as gh pr create ([#1544](https://github.com/chris-yyau/busdriver/issues/1544)) ([#1558](https://github.com/chris-yyau/busdriver/issues/1558)) ([4f01b7c](https://github.com/chris-yyau/busdriver/commit/4f01b7c8552d93534e775ae7cde01cf717aabebf))

## [6.5.31](https://github.com/chris-yyau/busdriver/compare/v6.5.30...v6.5.31) (2026-12-22)


### Bug Fixes

* **gates:** follow a nested env -S behind launcher options and operands ([#1372](https://github.com/chris-yyau/busdriver/issues/1372)) ([#1555](https://github.com/chris-yyau/busdriver/issues/1555)) ([1f84e9b](https://github.com/chris-yyau/busdriver/commit/1f84e9b3c5659241b70165880d8a46806dabe8df))

## [6.5.30](https://github.com/chris-yyau/busdriver/compare/v6.5.29...v6.5.30) (2026-12-21)


### Bug Fixes

* **careful-guard:** read past a quote in here-document text ([#1530](https://github.com/chris-yyau/busdriver/issues/1530)) ([#1553](https://github.com/chris-yyau/busdriver/issues/1553)) ([4ca3237](https://github.com/chris-yyau/busdriver/commit/4ca3237b5bef77eb16a69d5e84c81f3823cc038d)), closes [#1456](https://github.com/chris-yyau/busdriver/issues/1456) [#1498](https://github.com/chris-yyau/busdriver/issues/1498)

## [6.5.29](https://github.com/chris-yyau/busdriver/compare/v6.5.28...v6.5.29) (2026-12-21)


### Bug Fixes

* **gates:** end a here-document's opener line outside its substitutions ([#1467](https://github.com/chris-yyau/busdriver/issues/1467)) ([#1548](https://github.com/chris-yyau/busdriver/issues/1548)) ([3d58cd4](https://github.com/chris-yyau/busdriver/commit/3d58cd43872285513477c3523c69f47127c27a45))

## [6.5.28](https://github.com/chris-yyau/busdriver/compare/v6.5.27...v6.5.28) (2026-12-21)


### Bug Fixes

* **council:** drop the Skeptic's zero-context claim ([#1539](https://github.com/chris-yyau/busdriver/issues/1539)) ([#1545](https://github.com/chris-yyau/busdriver/issues/1545)) ([48a96e1](https://github.com/chris-yyau/busdriver/commit/48a96e182e7418ac22d49208aca6b56a0d6fa5bc)), closes [#1364](https://github.com/chris-yyau/busdriver/issues/1364)

## [6.5.27](https://github.com/chris-yyau/busdriver/compare/v6.5.26...v6.5.27) (2026-12-21)


### Bug Fixes

* **gates:** read zsh's >! and &>| redirections too ([#1479](https://github.com/chris-yyau/busdriver/issues/1479)) ([#1543](https://github.com/chris-yyau/busdriver/issues/1543)) ([7f8675f](https://github.com/chris-yyau/busdriver/commit/7f8675ffde503c7821f092269caade360243f627)), closes [#1362](https://github.com/chris-yyau/busdriver/issues/1362) [#1541](https://github.com/chris-yyau/busdriver/issues/1541)

## [6.5.26](https://github.com/chris-yyau/busdriver/compare/v6.5.25...v6.5.26) (2026-12-21)


### Bug Fixes

* **sdd:** take the final review base from the live remote ([#1494](https://github.com/chris-yyau/busdriver/issues/1494)) ([#1542](https://github.com/chris-yyau/busdriver/issues/1542)) ([8b09284](https://github.com/chris-yyau/busdriver/commit/8b092849ecb535e139f336b2ccc128a16975a280))

## [6.5.25](https://github.com/chris-yyau/busdriver/compare/v6.5.24...v6.5.25) (2026-12-20)


### Bug Fixes

* **blueprint-review:** tell the arbiter to ignore forwarded session messages ([#1364](https://github.com/chris-yyau/busdriver/issues/1364)) ([#1538](https://github.com/chris-yyau/busdriver/issues/1538)) ([c032dea](https://github.com/chris-yyau/busdriver/commit/c032dea026c4b6f1cc84a056622fed21453081aa))

## [6.5.24](https://github.com/chris-yyau/busdriver/compare/v6.5.23...v6.5.24) (2026-12-20)


### Bug Fixes

* **gates:** read the launcher spellings [#1272](https://github.com/chris-yyau/busdriver/issues/1272) left on the old reading ([#1376](https://github.com/chris-yyau/busdriver/issues/1376)) ([#1536](https://github.com/chris-yyau/busdriver/issues/1536)) ([7a74be0](https://github.com/chris-yyau/busdriver/commit/7a74be06e448823b53fc023341863809fcf65014))

## [6.5.23](https://github.com/chris-yyau/busdriver/compare/v6.5.22...v6.5.23) (2026-12-20)


### Bug Fixes

* **pr-grind:** cap how often Completion re-enters the loop ([#1363](https://github.com/chris-yyau/busdriver/issues/1363)) ([#1537](https://github.com/chris-yyau/busdriver/issues/1537)) ([f4b2b5a](https://github.com/chris-yyau/busdriver/commit/f4b2b5a5310c1df41ca8885b92935b6e3cef267f))

## [6.5.22](https://github.com/chris-yyau/busdriver/compare/v6.5.21...v6.5.22) (2026-12-20)


### Bug Fixes

* **litmus:** review a merge of main on what git did not merge by itself ([#1365](https://github.com/chris-yyau/busdriver/issues/1365)) ([#1505](https://github.com/chris-yyau/busdriver/issues/1505)) ([c1ade63](https://github.com/chris-yyau/busdriver/commit/c1ade638b4b5dd7afaa6cd30c69e75a0fa0817a2))

## [6.5.21](https://github.com/chris-yyau/busdriver/compare/v6.5.20...v6.5.21) (2026-12-20)


### Bug Fixes

* **gates:** read a glob command word the same way under every hash seed ([#1491](https://github.com/chris-yyau/busdriver/issues/1491)) ([#1534](https://github.com/chris-yyau/busdriver/issues/1534)) ([7bbf6ac](https://github.com/chris-yyau/busdriver/commit/7bbf6ac233321306b1dae387e97fa41402b5db2e))

## [6.5.20](https://github.com/chris-yyau/busdriver/compare/v6.5.19...v6.5.20) (2026-12-19)


### Bug Fixes

* **gates:** drop the backslash bash drops in double quotes ([#1523](https://github.com/chris-yyau/busdriver/issues/1523), [#1526](https://github.com/chris-yyau/busdriver/issues/1526)) ([#1533](https://github.com/chris-yyau/busdriver/issues/1533)) ([73fe885](https://github.com/chris-yyau/busdriver/commit/73fe885effde913ecb63942f993c0f6fb2848bd9))

## [6.5.19](https://github.com/chris-yyau/busdriver/compare/v6.5.18...v6.5.19) (2026-12-19)


### Bug Fixes

* **gates:** read commands after a quote in here-document text ([#1456](https://github.com/chris-yyau/busdriver/issues/1456), [#1498](https://github.com/chris-yyau/busdriver/issues/1498)) ([#1520](https://github.com/chris-yyau/busdriver/issues/1520)) ([d3dff16](https://github.com/chris-yyau/busdriver/commit/d3dff16d394faceb687c439ec1cd1f785c44692a)), closes [#1524](https://github.com/chris-yyau/busdriver/issues/1524)

## [6.5.18](https://github.com/chris-yyau/busdriver/compare/v6.5.17...v6.5.18) (2026-12-19)


### Bug Fixes

* **gates:** check for an unclear git word past comments and redirections ([#1475](https://github.com/chris-yyau/busdriver/issues/1475)) ([#1527](https://github.com/chris-yyau/busdriver/issues/1527)) ([1c2f194](https://github.com/chris-yyau/busdriver/commit/1c2f194c568449ea8e13c8904506237945cf5913))

## [6.5.17](https://github.com/chris-yyau/busdriver/compare/v6.5.16...v6.5.17) (2026-12-19)


### Bug Fixes

* **gates:** block gh pr create that names another repository ([#1405](https://github.com/chris-yyau/busdriver/issues/1405)) ([#1522](https://github.com/chris-yyau/busdriver/issues/1522)) ([3bf26b4](https://github.com/chris-yyau/busdriver/commit/3bf26b4749732f5c48bb4e0d31d40d3b7ee325b1)), closes [#641](https://github.com/chris-yyau/busdriver/issues/641)

## [6.5.16](https://github.com/chris-yyau/busdriver/compare/v6.5.15...v6.5.16) (2026-12-19)


### Bug Fixes

* **gates:** read a command past a quote in a comment on its cd line ([#1461](https://github.com/chris-yyau/busdriver/issues/1461)) ([#1521](https://github.com/chris-yyau/busdriver/issues/1521)) ([919743b](https://github.com/chris-yyau/busdriver/commit/919743b5c84ae64d8ecde4191911d650fa1710ce))

## [6.5.15](https://github.com/chris-yyau/busdriver/compare/v6.5.14...v6.5.15) (2026-12-19)


### Bug Fixes

* **gates:** refuse a reversed-range bracket word instead of crashing on Python 3.9 ([#1512](https://github.com/chris-yyau/busdriver/issues/1512)) ([#1519](https://github.com/chris-yyau/busdriver/issues/1519)) ([bd92438](https://github.com/chris-yyau/busdriver/commit/bd9243801c41008d8fe199cddf39a38db3291baf))

## [6.5.14](https://github.com/chris-yyau/busdriver/compare/v6.5.13...v6.5.14) (2026-12-19)


### Bug Fixes

* **gates:** raise careful-guard and no-verify deadlines past parser fallbacks ([#1516](https://github.com/chris-yyau/busdriver/issues/1516)) ([#1518](https://github.com/chris-yyau/busdriver/issues/1518)) ([bfe6d2f](https://github.com/chris-yyau/busdriver/commit/bfe6d2f2aea285b40f82b96e1c8ec28b7bd517ad)), closes [#1513](https://github.com/chris-yyau/busdriver/issues/1513)

## [6.5.13](https://github.com/chris-yyau/busdriver/compare/v6.5.12...v6.5.13) (2026-12-19)


### Bug Fixes

* **gates:** block a command whose parse outlives the hook timeout ([#1513](https://github.com/chris-yyau/busdriver/issues/1513)) ([#1517](https://github.com/chris-yyau/busdriver/issues/1517)) ([ea566ee](https://github.com/chris-yyau/busdriver/commit/ea566eecb29135b1197514e36c7039eea20c69cb))

## [6.5.12](https://github.com/chris-yyau/busdriver/compare/v6.5.11...v6.5.12) (2026-12-18)


### Bug Fixes

* **gates:** block a command nested past what the gates read ([#1508](https://github.com/chris-yyau/busdriver/issues/1508)) ([#1515](https://github.com/chris-yyau/busdriver/issues/1515)) ([c58f806](https://github.com/chris-yyau/busdriver/commit/c58f8065c579d8452b04f459b24381de1183b3fe))

## [6.5.11](https://github.com/chris-yyau/busdriver/compare/v6.5.10...v6.5.11) (2026-12-18)


### Bug Fixes

* **gates:** read gh pr -R o/r merge and (git commit) as what they run ([#1419](https://github.com/chris-yyau/busdriver/issues/1419)) ([#1510](https://github.com/chris-yyau/busdriver/issues/1510)) ([ae9dfec](https://github.com/chris-yyau/busdriver/commit/ae9dfec393574a602b8937a5abf70781602c7554))

## [6.5.10](https://github.com/chris-yyau/busdriver/compare/v6.5.9...v6.5.10) (2026-12-17)


### Bug Fixes

* **gates:** see a git or gh command five substitutions deep again ([#1502](https://github.com/chris-yyau/busdriver/issues/1502)) ([#1506](https://github.com/chris-yyau/busdriver/issues/1506)) ([1775a66](https://github.com/chris-yyau/busdriver/commit/1775a669d236af2e827f08733f3fe614c5645bb8))

## [6.5.9](https://github.com/chris-yyau/busdriver/compare/v6.5.8...v6.5.9) (2026-12-17)


### Bug Fixes

* **pr-grind:** stop telling the worker it commits and pushes ([#1465](https://github.com/chris-yyau/busdriver/issues/1465)) ([#1499](https://github.com/chris-yyau/busdriver/issues/1499)) ([fd5a5af](https://github.com/chris-yyau/busdriver/commit/fd5a5af72b93a34db2153e7fc9b0b6418b213c96)), closes [#558](https://github.com/chris-yyau/busdriver/issues/558)

## [6.5.8](https://github.com/chris-yyau/busdriver/compare/v6.5.7...v6.5.8) (2026-12-17)


### Bug Fixes

* **gates:** read a word of unclosed brackets in linear time ([#1493](https://github.com/chris-yyau/busdriver/issues/1493)) ([#1503](https://github.com/chris-yyau/busdriver/issues/1503)) ([aed3421](https://github.com/chris-yyau/busdriver/commit/aed342132834dbad498a27034ddd37ee1fc9836b))

## [6.5.7](https://github.com/chris-yyau/busdriver/compare/v6.5.6...v6.5.7) (2026-12-17)


### Bug Fixes

* **gates:** see a substitution after an apostrophe in double quotes ([#1457](https://github.com/chris-yyau/busdriver/issues/1457)) ([#1500](https://github.com/chris-yyau/busdriver/issues/1500)) ([e85d24b](https://github.com/chris-yyau/busdriver/commit/e85d24bf9a4bf256f9be85476cec7b626f453414))

## [6.5.6](https://github.com/chris-yyau/busdriver/compare/v6.5.5...v6.5.6) (2026-12-17)


### Bug Fixes

* **litmus:** give current timeout advice in review messages ([#1486](https://github.com/chris-yyau/busdriver/issues/1486)) ([#1497](https://github.com/chris-yyau/busdriver/issues/1497)) ([1bbb2e6](https://github.com/chris-yyau/busdriver/commit/1bbb2e6f5c2f1d13616b605af1174729a8c00409)), closes [#864](https://github.com/chris-yyau/busdriver/issues/864)

## [6.5.5](https://github.com/chris-yyau/busdriver/compare/v6.5.4...v6.5.5) (2026-12-17)


### Bug Fixes

* **skills:** start new worktrees from the remote's default branch (CHR-59) ([#1495](https://github.com/chris-yyau/busdriver/issues/1495)) ([8cc36f1](https://github.com/chris-yyau/busdriver/commit/8cc36f18a118028532a25bba756cbd52ca32a7f4)), closes [#1492](https://github.com/chris-yyau/busdriver/issues/1492)

## [6.5.4](https://github.com/chris-yyau/busdriver/compare/v6.5.3...v6.5.4) (2026-12-17)


### Bug Fixes

* **ack-ledger:** accept one more Codex clean receipt phrase ([#1483](https://github.com/chris-yyau/busdriver/issues/1483)) ([#1488](https://github.com/chris-yyau/busdriver/issues/1488)) ([c37cffb](https://github.com/chris-yyau/busdriver/commit/c37cffb0c888a1bac9cbacb92854f9f089a0ea72)), closes [#1102](https://github.com/chris-yyau/busdriver/issues/1102)

## [6.5.3](https://github.com/chris-yyau/busdriver/compare/v6.5.2...v6.5.3) (2026-12-17)


### Bug Fixes

* **gates:** read a command past its redirections ([#1362](https://github.com/chris-yyau/busdriver/issues/1362)) ([#1480](https://github.com/chris-yyau/busdriver/issues/1480)) ([3bfcfe8](https://github.com/chris-yyau/busdriver/commit/3bfcfe8738e1bf3f05fd74697a1bcf6154d0ca38)), closes [#1485](https://github.com/chris-yyau/busdriver/issues/1485) [#1485](https://github.com/chris-yyau/busdriver/issues/1485)

## [6.5.2](https://github.com/chris-yyau/busdriver/compare/v6.5.1...v6.5.2) (2026-12-17)


### Bug Fixes

* **hooks:** judge the dev-server command word as the shell runs it ([#1436](https://github.com/chris-yyau/busdriver/issues/1436)) ([#1490](https://github.com/chris-yyau/busdriver/issues/1490)) ([fd2eaa2](https://github.com/chris-yyau/busdriver/commit/fd2eaa2e8b32720ca48fc3e4d6790516f3ece60f))

## [6.5.1](https://github.com/chris-yyau/busdriver/compare/v6.5.0...v6.5.1) (2026-12-17)


### Bug Fixes

* **litmus:** drop the 10-minute timeout cap the skill still claimed ([#1473](https://github.com/chris-yyau/busdriver/issues/1473)) ([#1487](https://github.com/chris-yyau/busdriver/issues/1487)) ([722799c](https://github.com/chris-yyau/busdriver/commit/722799c1d0688a798af1581e2488957f694e9734)), closes [#864](https://github.com/chris-yyau/busdriver/issues/864) [#864](https://github.com/chris-yyau/busdriver/issues/864)

# [6.5.0](https://github.com/chris-yyau/busdriver/compare/v6.4.67...v6.5.0) (2026-12-17)


### Features

* **gates:** check skipped git hooks on the shared command reader ([#1439](https://github.com/chris-yyau/busdriver/issues/1439), [#1435](https://github.com/chris-yyau/busdriver/issues/1435)) ([#1481](https://github.com/chris-yyau/busdriver/issues/1481)) ([8e324e9](https://github.com/chris-yyau/busdriver/commit/8e324e909d0e853418e69469b77329f61a7c7675))

## [6.4.67](https://github.com/chris-yyau/busdriver/compare/v6.4.66...v6.4.67) (2026-12-17)


### Bug Fixes

* **ultra-oracle:** claim the guard lock with an exclusive create, not mkdir ([#1470](https://github.com/chris-yyau/busdriver/issues/1470)) ([#1482](https://github.com/chris-yyau/busdriver/issues/1482)) ([2c6d327](https://github.com/chris-yyau/busdriver/commit/2c6d327bffcfa23b206cba4d5a8f2cd39976092b))

## [6.4.66](https://github.com/chris-yyau/busdriver/compare/v6.4.65...v6.4.66) (2026-12-17)


### Performance Improvements

* **litmus:** load the cycle ledger text only when needed ([#1316](https://github.com/chris-yyau/busdriver/issues/1316)) ([#1472](https://github.com/chris-yyau/busdriver/issues/1472)) ([dc62132](https://github.com/chris-yyau/busdriver/commit/dc62132e70162b67892e3d809070a52686e9d7f2))

## [6.4.65](https://github.com/chris-yyau/busdriver/compare/v6.4.64...v6.4.65) (2026-12-17)


### Bug Fixes

* **gates:** keep the reviewed-commit record on a rebase or amend ([#1399](https://github.com/chris-yyau/busdriver/issues/1399)) ([#1474](https://github.com/chris-yyau/busdriver/issues/1474)) ([99109c0](https://github.com/chris-yyau/busdriver/commit/99109c083d707580fca563386e0e97e9a90b9345))

## [6.4.64](https://github.com/chris-yyau/busdriver/compare/v6.4.63...v6.4.64) (2026-12-17)


### Bug Fixes

* **gates:** read a command past its comments ([#1469](https://github.com/chris-yyau/busdriver/issues/1469)) ([36d03e4](https://github.com/chris-yyau/busdriver/commit/36d03e4bbf0c8b6e738004e3fd2d1ac45cf4eae7)), closes [#1133](https://github.com/chris-yyau/busdriver/issues/1133) [#1428](https://github.com/chris-yyau/busdriver/issues/1428) [#1252](https://github.com/chris-yyau/busdriver/issues/1252)

## [6.4.63](https://github.com/chris-yyau/busdriver/compare/v6.4.62...v6.4.63) (2026-12-16)


### Performance Improvements

* **gates:** make the block-no-verify subcommand search linear ([#1442](https://github.com/chris-yyau/busdriver/issues/1442)) ([#1466](https://github.com/chris-yyau/busdriver/issues/1466)) ([9437a51](https://github.com/chris-yyau/busdriver/commit/9437a51abdd62ab8e81f18ef4700d0a355ebf63f))

## [6.4.62](https://github.com/chris-yyau/busdriver/compare/v6.4.61...v6.4.62) (2026-12-16)


### Performance Improvements

* **pr-grinder:** load the dismissal commands only when needed ([#1316](https://github.com/chris-yyau/busdriver/issues/1316)) ([#1464](https://github.com/chris-yyau/busdriver/issues/1464)) ([92bc63d](https://github.com/chris-yyau/busdriver/commit/92bc63ddd78808316d31c8dcf5e7e0a3a79a25ac))

## [6.4.61](https://github.com/chris-yyau/busdriver/compare/v6.4.60...v6.4.61) (2026-12-16)


### Bug Fixes

* **litmus:** a backstop FAIL lets a plain commit-mode init retire the PR cycle ([#1429](https://github.com/chris-yyau/busdriver/issues/1429)) ([#1462](https://github.com/chris-yyau/busdriver/issues/1462)) ([dc6afc4](https://github.com/chris-yyau/busdriver/commit/dc6afc491d36269b01b050a606cbd7a044b84efd))

## [6.4.60](https://github.com/chris-yyau/busdriver/compare/v6.4.59...v6.4.60) (2026-12-16)


### Performance Improvements

* **pr-grind:** load the manual push recovery only when needed ([#1316](https://github.com/chris-yyau/busdriver/issues/1316)) ([#1463](https://github.com/chris-yyau/busdriver/issues/1463)) ([afbca47](https://github.com/chris-yyau/busdriver/commit/afbca47a9b6117357a777f8db9c8cba7f069d2d8))

## [6.4.59](https://github.com/chris-yyau/busdriver/compare/v6.4.58...v6.4.59) (2026-12-16)


### Bug Fixes

* **gates:** match pre-filter words with linear globs ([#1403](https://github.com/chris-yyau/busdriver/issues/1403)) ([#1459](https://github.com/chris-yyau/busdriver/issues/1459)) ([8138a0d](https://github.com/chris-yyau/busdriver/commit/8138a0d291335fb4465da5d55f1885a9a722356b))

## [6.4.58](https://github.com/chris-yyau/busdriver/compare/v6.4.57...v6.4.58) (2026-12-15)


### Bug Fixes

* **ultra-oracle:** accept Astra Pro answers ([#1452](https://github.com/chris-yyau/busdriver/issues/1452)) ([#1455](https://github.com/chris-yyau/busdriver/issues/1455)) ([c7e3a3d](https://github.com/chris-yyau/busdriver/commit/c7e3a3d6d7b11d5c3f2657762c9f809534cf43cb))

## [6.4.57](https://github.com/chris-yyau/busdriver/compare/v6.4.56...v6.4.57) (2026-12-15)


### Bug Fixes

* **gates:** config-protection matches config names in any letter case ([#1432](https://github.com/chris-yyau/busdriver/issues/1432)) ([#1454](https://github.com/chris-yyau/busdriver/issues/1454)) ([2dd85c5](https://github.com/chris-yyau/busdriver/commit/2dd85c5cd26e3311a4032cc2ebe12440197c5b50))

## [6.4.56](https://github.com/chris-yyau/busdriver/compare/v6.4.55...v6.4.56) (2026-12-15)


### Bug Fixes

* **pr-grind:** route a verdict-less ack re-query to env, and check the head lookup's exit ([#1209](https://github.com/chris-yyau/busdriver/issues/1209)) ([#1450](https://github.com/chris-yyau/busdriver/issues/1450)) ([70ff1d9](https://github.com/chris-yyau/busdriver/commit/70ff1d9fe74be8d9888007573b5a700526162d60)), closes [#1167](https://github.com/chris-yyau/busdriver/issues/1167)

## [6.4.55](https://github.com/chris-yyau/busdriver/compare/v6.4.54...v6.4.55) (2026-12-15)


### Bug Fixes

* **gates:** merge gate and completion count the head commit's own checks ([#1406](https://github.com/chris-yyau/busdriver/issues/1406)) ([#1448](https://github.com/chris-yyau/busdriver/issues/1448)) ([4fe08fe](https://github.com/chris-yyau/busdriver/commit/4fe08fec7cafc79ad69a99f52e97f03b5b30818d)), closes [#1384](https://github.com/chris-yyau/busdriver/issues/1384) [#1447](https://github.com/chris-yyau/busdriver/issues/1447)

## [6.4.54](https://github.com/chris-yyau/busdriver/compare/v6.4.53...v6.4.54) (2026-12-15)


### Bug Fixes

* **gate:** decode $'…' escapes in a third marker_check reading ([#1239](https://github.com/chris-yyau/busdriver/issues/1239)) ([#1424](https://github.com/chris-yyau/busdriver/issues/1424)) ([bcabc5f](https://github.com/chris-yyau/busdriver/commit/bcabc5f292eac5c606078bb3cd54f6070fd6329d)), closes [#1085](https://github.com/chris-yyau/busdriver/issues/1085)

## [6.4.53](https://github.com/chris-yyau/busdriver/compare/v6.4.52...v6.4.53) (2026-12-15)


### Bug Fixes

* **gates:** block-no-verify checks the plain spelling of re-cased git words ([#1415](https://github.com/chris-yyau/busdriver/issues/1415)) ([#1443](https://github.com/chris-yyau/busdriver/issues/1443)) ([a9bfcf1](https://github.com/chris-yyau/busdriver/commit/a9bfcf16064bf600da07e18fab67e5b183c073a8)), closes [#1440](https://github.com/chris-yyau/busdriver/issues/1440) [#1437](https://github.com/chris-yyau/busdriver/issues/1437)

## [6.4.52](https://github.com/chris-yyau/busdriver/compare/v6.4.51...v6.4.52) (2026-12-15)


### Bug Fixes

* **gates:** block-no-verify blocks a check that runs past 5000 ms ([#1437](https://github.com/chris-yyau/busdriver/issues/1437)) ([#1441](https://github.com/chris-yyau/busdriver/issues/1441)) ([4cdb01f](https://github.com/chris-yyau/busdriver/commit/4cdb01f5fb87c967c7475174c824a0f50e4b8ebc)), closes [#1339](https://github.com/chris-yyau/busdriver/issues/1339) [#1439](https://github.com/chris-yyau/busdriver/issues/1439)

## [6.4.51](https://github.com/chris-yyau/busdriver/compare/v6.4.50...v6.4.51) (2026-12-13)


### Performance Improvements

* **gates:** skip node for config-protection when no protected name can match ([#1314](https://github.com/chris-yyau/busdriver/issues/1314)) ([#1431](https://github.com/chris-yyau/busdriver/issues/1431)) ([c52cc7d](https://github.com/chris-yyau/busdriver/commit/c52cc7ddc7f213ab8a1e33b8df75ae0c879ea798))

## [6.4.50](https://github.com/chris-yyau/busdriver/compare/v6.4.49...v6.4.50) (2026-12-12)


### Bug Fixes

* **blueprint-review:** refuse to review a document another user owns ([#1422](https://github.com/chris-yyau/busdriver/issues/1422)) ([#1427](https://github.com/chris-yyau/busdriver/issues/1427)) ([9b4b27a](https://github.com/chris-yyau/busdriver/commit/9b4b27a9bb9d6964b995a37bd006da6164114534))

## [6.4.49](https://github.com/chris-yyau/busdriver/compare/v6.4.48...v6.4.49) (2026-12-12)


### Performance Improvements

* **gates:** start fewer interpreters in the always-on shell gates ([#1314](https://github.com/chris-yyau/busdriver/issues/1314)) ([#1423](https://github.com/chris-yyau/busdriver/issues/1423)) ([3c65796](https://github.com/chris-yyau/busdriver/commit/3c6579664dc3e84cbec5099d6320220ae41fa784))

## [6.4.48](https://github.com/chris-yyau/busdriver/compare/v6.4.47...v6.4.48) (2026-12-12)


### Bug Fixes

* **blueprint-review:** let --continue run on a document another user owns ([#1398](https://github.com/chris-yyau/busdriver/issues/1398)) ([#1418](https://github.com/chris-yyau/busdriver/issues/1418)) ([f870ae0](https://github.com/chris-yyau/busdriver/commit/f870ae0f73561af430b5689a4763173a4fc20733))

## [6.4.47](https://github.com/chris-yyau/busdriver/compare/v6.4.46...v6.4.47) (2026-12-12)


### Bug Fixes

* **gate:** read $'…' and $"…" command words as bash decodes them ([#1400](https://github.com/chris-yyau/busdriver/issues/1400)) ([#1411](https://github.com/chris-yyau/busdriver/issues/1411)) ([8b2ffd9](https://github.com/chris-yyau/busdriver/commit/8b2ffd92287e49f3ac463a0676f002091ceb7b91)), closes [#1251](https://github.com/chris-yyau/busdriver/issues/1251) [#1251](https://github.com/chris-yyau/busdriver/issues/1251)

## [6.4.46](https://github.com/chris-yyau/busdriver/compare/v6.4.45...v6.4.46) (2026-12-12)


### Performance Improvements

* **hooks:** skip node in the JS gates when the verdict is already known ([#1314](https://github.com/chris-yyau/busdriver/issues/1314)) ([#1416](https://github.com/chris-yyau/busdriver/issues/1416)) ([d80f23f](https://github.com/chris-yyau/busdriver/commit/d80f23fa863860a7fd429aafaa7ec0643aab90bd))

## [6.4.45](https://github.com/chris-yyau/busdriver/compare/v6.4.44...v6.4.45) (2026-12-12)


### Bug Fixes

* **blueprint-review:** keep a PENDING another writer set during --continue ([#1396](https://github.com/chris-yyau/busdriver/issues/1396)) ([#1414](https://github.com/chris-yyau/busdriver/issues/1414)) ([65288a4](https://github.com/chris-yyau/busdriver/commit/65288a4f323cedc614c8ba86d19b4b2ea240a665))

## [6.4.44](https://github.com/chris-yyau/busdriver/compare/v6.4.43...v6.4.44) (2026-12-12)


### Bug Fixes

* **gate:** bound the env walk behind ref-ff-gate's IFS-split check ([#1351](https://github.com/chris-yyau/busdriver/issues/1351)) ([#1409](https://github.com/chris-yyau/busdriver/issues/1409)) ([9a73d3e](https://github.com/chris-yyau/busdriver/commit/9a73d3e510929fa5e99902d45ca580b67d1ddec8)), closes [#1408](https://github.com/chris-yyau/busdriver/issues/1408)

## [6.4.43](https://github.com/chris-yyau/busdriver/compare/v6.4.42...v6.4.43) (2026-12-12)


### Bug Fixes

* **pr-grind:** read check-wait's checks for the PR head commit ([#1384](https://github.com/chris-yyau/busdriver/issues/1384)) ([#1407](https://github.com/chris-yyau/busdriver/issues/1407)) ([ae5d92c](https://github.com/chris-yyau/busdriver/commit/ae5d92ca5a7fa1d60f112b4e83f5d402999e7af0))

## [6.4.42](https://github.com/chris-yyau/busdriver/compare/v6.4.41...v6.4.42) (2026-12-12)


### Bug Fixes

* **gate:** refuse a Bash call whose commits or PR creates name two repositories ([#1305](https://github.com/chris-yyau/busdriver/issues/1305)) ([#1404](https://github.com/chris-yyau/busdriver/issues/1404)) ([feca008](https://github.com/chris-yyau/busdriver/commit/feca008273ad92116468c8cf1e347966ed679f10))

## [6.4.41](https://github.com/chris-yyau/busdriver/compare/v6.4.40...v6.4.41) (2026-12-11)


### Bug Fixes

* **blueprint-review:** publish init state and pointer by rename, state first ([#1378](https://github.com/chris-yyau/busdriver/issues/1378)) ([#1402](https://github.com/chris-yyau/busdriver/issues/1402)) ([7b0aab5](https://github.com/chris-yyau/busdriver/commit/7b0aab5ccdb64647d81815cd8367f2b455a69d42))

## [6.4.40](https://github.com/chris-yyau/busdriver/compare/v6.4.39...v6.4.40) (2026-12-11)


### Bug Fixes

* **gate:** let the pre-filters see a command word the shell joins from pieces ([#1287](https://github.com/chris-yyau/busdriver/issues/1287)) ([#1401](https://github.com/chris-yyau/busdriver/issues/1401)) ([fd2a4a5](https://github.com/chris-yyau/busdriver/commit/fd2a4a531e25ce175476bae75688b874b2ff63ec))

## [6.4.39](https://github.com/chris-yyau/busdriver/compare/v6.4.38...v6.4.39) (2026-12-11)


### Bug Fixes

* **gate:** follow env through a launcher to a nested env -S ([#1390](https://github.com/chris-yyau/busdriver/issues/1390)) ([#1394](https://github.com/chris-yyau/busdriver/issues/1394)) ([62d210a](https://github.com/chris-yyau/busdriver/commit/62d210a5438761c7247782c7e19dd834b373c78d)), closes [#1340](https://github.com/chris-yyau/busdriver/issues/1340) [#1372](https://github.com/chris-yyau/busdriver/issues/1372)

## [6.4.38](https://github.com/chris-yyau/busdriver/compare/v6.4.37...v6.4.38) (2026-12-11)


### Bug Fixes

* **blueprint-review:** put the document back when --continue rolls back ([#1374](https://github.com/chris-yyau/busdriver/issues/1374)) ([#1393](https://github.com/chris-yyau/busdriver/issues/1393)) ([a9f18f5](https://github.com/chris-yyau/busdriver/commit/a9f18f57f6f01ddc019dec86d7967775e2dace4e))

## [6.4.37](https://github.com/chris-yyau/busdriver/compare/v6.4.36...v6.4.37) (2026-12-11)


### Bug Fixes

* **gate:** refuse names that fold together on the gate-integrity surface ([#1387](https://github.com/chris-yyau/busdriver/issues/1387)) ([#1395](https://github.com/chris-yyau/busdriver/issues/1395)) ([d76437c](https://github.com/chris-yyau/busdriver/commit/d76437c2f17ee4aa43acf08274a161bcd7522cdd))

## [6.4.36](https://github.com/chris-yyau/busdriver/compare/v6.4.35...v6.4.36) (2026-12-11)


### Bug Fixes

* **gate:** lock the scripts/lib modules the node hooks require ([#1343](https://github.com/chris-yyau/busdriver/issues/1343)) ([#1388](https://github.com/chris-yyau/busdriver/issues/1388)) ([eb72926](https://github.com/chris-yyau/busdriver/commit/eb729265266fa1b1c4168dbbfbb8f72628a387ef))

## [6.4.35](https://github.com/chris-yyau/busdriver/compare/v6.4.34...v6.4.35) (2026-12-11)


### Performance Improvements

* **hooks:** derive HOME in-process in the containment wrappers ([#1313](https://github.com/chris-yyau/busdriver/issues/1313)) ([#1391](https://github.com/chris-yyau/busdriver/issues/1391)) ([4208b7e](https://github.com/chris-yyau/busdriver/commit/4208b7e8db6af2206035f42b88ba7bc4e1dfd0e9)), closes [#1389](https://github.com/chris-yyau/busdriver/issues/1389)

## [6.4.34](https://github.com/chris-yyau/busdriver/compare/v6.4.33...v6.4.34) (2026-12-11)


### Bug Fixes

* **gate:** follow a nested env to its -S payload ([#1340](https://github.com/chris-yyau/busdriver/issues/1340)) ([#1366](https://github.com/chris-yyau/busdriver/issues/1366)) ([12fdf95](https://github.com/chris-yyau/busdriver/commit/12fdf95b427d76fc2e7866288a3a25e6a614e2a1))

## [6.4.33](https://github.com/chris-yyau/busdriver/compare/v6.4.32...v6.4.33) (2026-12-10)


### Bug Fixes

* **blueprint-review:** report failed state and pointer writes at init ([#1371](https://github.com/chris-yyau/busdriver/issues/1371)) ([#1380](https://github.com/chris-yyau/busdriver/issues/1380)) ([2b7bcd5](https://github.com/chris-yyau/busdriver/commit/2b7bcd530a81fc940e4c55b24d317d9df350420e)), closes [#1378](https://github.com/chris-yyau/busdriver/issues/1378)

## [6.4.32](https://github.com/chris-yyau/busdriver/compare/v6.4.31...v6.4.32) (2026-12-10)


### Bug Fixes

* **gate:** read launcher option values before the command ([#1272](https://github.com/chris-yyau/busdriver/issues/1272)) ([#1377](https://github.com/chris-yyau/busdriver/issues/1377)) ([a40ba39](https://github.com/chris-yyau/busdriver/commit/a40ba391fadf1d65e028f0fb379839d65c59a32e))

## [6.4.31](https://github.com/chris-yyau/busdriver/compare/v6.4.30...v6.4.31) (2026-12-10)


### Performance Improvements

* **hooks:** run the dev-server-block gate in-process ([#1339](https://github.com/chris-yyau/busdriver/issues/1339)) ([#1373](https://github.com/chris-yyau/busdriver/issues/1373)) ([0131b2b](https://github.com/chris-yyau/busdriver/commit/0131b2bd9576857fbcf4793caec8014865dd7962))

## [6.4.30](https://github.com/chris-yyau/busdriver/compare/v6.4.29...v6.4.30) (2026-12-10)


### Bug Fixes

* **blueprint-review:** downgrade a stale PASS marker when init re-opens review ([#1321](https://github.com/chris-yyau/busdriver/issues/1321)) ([#1368](https://github.com/chris-yyau/busdriver/issues/1368)) ([167915c](https://github.com/chris-yyau/busdriver/commit/167915c4ce937159bfc2d194d44f3ef892e06594)), closes [#1371](https://github.com/chris-yyau/busdriver/issues/1371)

## [6.4.29](https://github.com/chris-yyau/busdriver/compare/v6.4.28...v6.4.29) (2026-12-10)


### Bug Fixes

* **review:** drop --mode plan from the agy stream-json review rung ([#1369](https://github.com/chris-yyau/busdriver/issues/1369)) ([#1370](https://github.com/chris-yyau/busdriver/issues/1370)) ([63d385b](https://github.com/chris-yyau/busdriver/commit/63d385bd07c08e26f20b4f1510b68676fe6990f3)), closes [#854](https://github.com/chris-yyau/busdriver/issues/854)

## [6.4.28](https://github.com/chris-yyau/busdriver/compare/v6.4.27...v6.4.28) (2026-12-09)


### Bug Fixes

* **pr-grind:** remove the pending marker through a script, not fence rm (CHR-48) ([#1360](https://github.com/chris-yyau/busdriver/issues/1360)) ([bec1ead](https://github.com/chris-yyau/busdriver/commit/bec1ead0edbc4dce7a61456bb09cb2d0c5ab32a2)), closes [#1167](https://github.com/chris-yyau/busdriver/issues/1167)

## [6.4.27](https://github.com/chris-yyau/busdriver/compare/v6.4.26...v6.4.27) (2026-12-09)


### Bug Fixes

* **pr-grind:** count Step 1 checks against the PR head commit ([#1278](https://github.com/chris-yyau/busdriver/issues/1278)) ([#1357](https://github.com/chris-yyau/busdriver/issues/1357)) ([39815e2](https://github.com/chris-yyau/busdriver/commit/39815e266b9fbe610aca4d6dc8f4dfa8395c7683))

## [6.4.26](https://github.com/chris-yyau/busdriver/compare/v6.4.25...v6.4.26) (2026-12-09)


### Bug Fixes

* **gate:** fold git and launcher names in the fast-forward detector ([#1326](https://github.com/chris-yyau/busdriver/issues/1326)) ([#1354](https://github.com/chris-yyau/busdriver/issues/1354)) ([d20d7a5](https://github.com/chris-yyau/busdriver/commit/d20d7a5d69f041e86e276f5965ef476743b10202)), closes [#1284](https://github.com/chris-yyau/busdriver/issues/1284) [#1257](https://github.com/chris-yyau/busdriver/issues/1257) [#1351](https://github.com/chris-yyau/busdriver/issues/1351)

## [6.4.25](https://github.com/chris-yyau/busdriver/compare/v6.4.24...v6.4.25) (2026-12-09)


### Performance Improvements

* **hooks:** withdraw the evaluate-session Stop hook ([#1336](https://github.com/chris-yyau/busdriver/issues/1336)) ([#1356](https://github.com/chris-yyau/busdriver/issues/1356)) ([0f64502](https://github.com/chris-yyau/busdriver/commit/0f64502ab559819335ef9499a383ef0280ee574b))

## [6.4.24](https://github.com/chris-yyau/busdriver/compare/v6.4.23...v6.4.24) (2026-12-09)


### Bug Fixes

* **gate:** end substitutions where the lexer says in the redirect check ([#1260](https://github.com/chris-yyau/busdriver/issues/1260)) ([#1334](https://github.com/chris-yyau/busdriver/issues/1334)) ([7560cf5](https://github.com/chris-yyau/busdriver/commit/7560cf584501226ebed7c3d0338fbbc79c1b0814)), closes [#tag](https://github.com/chris-yyau/busdriver/issues/tag) [#1328](https://github.com/chris-yyau/busdriver/issues/1328) [#1329](https://github.com/chris-yyau/busdriver/issues/1329) [#1329](https://github.com/chris-yyau/busdriver/issues/1329)

## [6.4.23](https://github.com/chris-yyau/busdriver/compare/v6.4.22...v6.4.23) (2026-12-09)


### Bug Fixes

* **pr-grind:** run the check-status parser with python3 -I ([#1279](https://github.com/chris-yyau/busdriver/issues/1279)) ([#1353](https://github.com/chris-yyau/busdriver/issues/1353)) ([e7b64d2](https://github.com/chris-yyau/busdriver/commit/e7b64d2800ad3a8a4b0ea521ba6f78df11de3cc4))

## [6.4.22](https://github.com/chris-yyau/busdriver/compare/v6.4.21...v6.4.22) (2026-12-09)


### Performance Improvements

* **hooks:** read only appended transcript lines in the Stop hooks ([#1336](https://github.com/chris-yyau/busdriver/issues/1336)) ([#1345](https://github.com/chris-yyau/busdriver/issues/1345)) ([4496d6d](https://github.com/chris-yyau/busdriver/commit/4496d6d88ac79bba3436b46b329b5579373ccaf8))

## [6.4.21](https://github.com/chris-yyau/busdriver/compare/v6.4.20...v6.4.21) (2026-12-09)


### Bug Fixes

* **ultraoracle:** accept the classless break J-send's clear leaves ([#1207](https://github.com/chris-yyau/busdriver/issues/1207)) ([#1350](https://github.com/chris-yyau/busdriver/issues/1350)) ([16dea68](https://github.com/chris-yyau/busdriver/commit/16dea68091db2fc7b86862376483f85fabf04224))

## [6.4.20](https://github.com/chris-yyau/busdriver/compare/v6.4.19...v6.4.20) (2026-12-09)


### Bug Fixes

* **hooks:** read tool_response in post-bash-pr-created ([#1335](https://github.com/chris-yyau/busdriver/issues/1335)) ([#1346](https://github.com/chris-yyau/busdriver/issues/1346)) ([94217b4](https://github.com/chris-yyau/busdriver/commit/94217b4b087080b667e8e2352261862d8de0e178))

## [6.4.19](https://github.com/chris-yyau/busdriver/compare/v6.4.18...v6.4.19) (2026-12-09)


### Bug Fixes

* **gate:** fold launcher names in the gate walks ([#1257](https://github.com/chris-yyau/busdriver/issues/1257)) ([#1332](https://github.com/chris-yyau/busdriver/issues/1332)) ([5a35560](https://github.com/chris-yyau/busdriver/commit/5a35560f184339a17def456d5f5d83edb45ac170)), closes [#1326](https://github.com/chris-yyau/busdriver/issues/1326) [#1340](https://github.com/chris-yyau/busdriver/issues/1340)

## [6.4.18](https://github.com/chris-yyau/busdriver/compare/v6.4.17...v6.4.18) (2026-12-09)


### Bug Fixes

* **ultra-oracle:** report a second connected browser as tab-group, not child-died ([#1310](https://github.com/chris-yyau/busdriver/issues/1310)) ([#1344](https://github.com/chris-yyau/busdriver/issues/1344)) ([c9974a3](https://github.com/chris-yyau/busdriver/commit/c9974a337cfcf9b7767bac50ec294304703fa753))

## [6.4.17](https://github.com/chris-yyau/busdriver/compare/v6.4.16...v6.4.17) (2026-12-09)


### Performance Improvements

* **hooks:** run session-end and cost-tracker in-process ([#1319](https://github.com/chris-yyau/busdriver/issues/1319)) ([#1337](https://github.com/chris-yyau/busdriver/issues/1337)) ([dff7787](https://github.com/chris-yyau/busdriver/commit/dff778724c01d62842b0fc09cc38a587125757e6))

## [6.4.16](https://github.com/chris-yyau/busdriver/compare/v6.4.15...v6.4.16) (2026-12-08)


### Bug Fixes

* **litmus:** count PR-mode attempts per branch across fix commits ([#1259](https://github.com/chris-yyau/busdriver/issues/1259)) ([#1331](https://github.com/chris-yyau/busdriver/issues/1331)) ([eadc646](https://github.com/chris-yyau/busdriver/commit/eadc6465748b90a72f66a759e61ef61008f14a84))

## [6.4.15](https://github.com/chris-yyau/busdriver/compare/v6.4.14...v6.4.15) (2026-12-08)


### Bug Fixes

* **gate:** name no owner when no file is found at a doc's recorded path (CHR-53) ([#1327](https://github.com/chris-yyau/busdriver/issues/1327)) ([0528c6a](https://github.com/chris-yyau/busdriver/commit/0528c6aa03fa14ca271024df755ee6a3b6f5ce97))

## [6.4.14](https://github.com/chris-yyau/busdriver/compare/v6.4.13...v6.4.14) (2026-12-08)


### Bug Fixes

* **ultra-oracle:** step trace in record.json on non-ok exits ([#1296](https://github.com/chris-yyau/busdriver/issues/1296)) ([#1322](https://github.com/chris-yyau/busdriver/issues/1322)) ([2c07946](https://github.com/chris-yyau/busdriver/commit/2c079460656510cc95c0a41efb6fe47af580022a))

## [6.4.13](https://github.com/chris-yyau/busdriver/compare/v6.4.12...v6.4.13) (2026-12-08)


### Performance Improvements

* **hooks:** keep post-bash-pr-created and console-warn off extra node starts ([#1319](https://github.com/chris-yyau/busdriver/issues/1319)) ([#1330](https://github.com/chris-yyau/busdriver/issues/1330)) ([eee498e](https://github.com/chris-yyau/busdriver/commit/eee498ef943675d2cd2c1bfd58148b59681a94fe))

## [6.4.12](https://github.com/chris-yyau/busdriver/compare/v6.4.11...v6.4.12) (2026-12-08)


### Performance Improvements

* **hooks:** make observe.sh opt-in (part 1d) ([#1324](https://github.com/chris-yyau/busdriver/issues/1324)) ([27a82d1](https://github.com/chris-yyau/busdriver/commit/27a82d13e823ede43d94a37d8b7870a5adcd5f9e)), closes [#1315](https://github.com/chris-yyau/busdriver/issues/1315)

## [6.4.11](https://github.com/chris-yyau/busdriver/compare/v6.4.10...v6.4.11) (2026-12-08)


### Bug Fixes

* **gate:** say "recorded path gone — status unknown", not "looks abandoned" (CHR-53) ([#1323](https://github.com/chris-yyau/busdriver/issues/1323)) ([63bf2f2](https://github.com/chris-yyau/busdriver/commit/63bf2f25af1fffda41852ea0669e74915ebad5fe))

## [6.4.10](https://github.com/chris-yyau/busdriver/compare/v6.4.9...v6.4.10) (2026-12-08)


### Bug Fixes

* **gate:** fold the git/gh command word in the commit, PR and merge gates ([#1284](https://github.com/chris-yyau/busdriver/issues/1284)) ([#1295](https://github.com/chris-yyau/busdriver/issues/1295)) ([1710cad](https://github.com/chris-yyau/busdriver/commit/1710cad9af6e21334145a0ac32e3217ce285d452)), closes [#634](https://github.com/chris-yyau/busdriver/issues/634) [#1247](https://github.com/chris-yyau/busdriver/issues/1247) [#1305](https://github.com/chris-yyau/busdriver/issues/1305) [#1306](https://github.com/chris-yyau/busdriver/issues/1306)

## [6.4.9](https://github.com/chris-yyau/busdriver/compare/v6.4.8...v6.4.9) (2026-12-08)


### Bug Fixes

* **gate:** a >&word redirect dups only when the word is all digits ([#1248](https://github.com/chris-yyau/busdriver/issues/1248)) ([#1307](https://github.com/chris-yyau/busdriver/issues/1307)) ([47fd5d8](https://github.com/chris-yyau/busdriver/commit/47fd5d8924de9d7459b44facb982f067e1173933)), closes [#1101](https://github.com/chris-yyau/busdriver/issues/1101)

## [6.4.8](https://github.com/chris-yyau/busdriver/compare/v6.4.7...v6.4.8) (2026-12-08)


### Performance Improvements

* **hooks:** delete 14 non-gate hook registrations (part 1a) ([#1290](https://github.com/chris-yyau/busdriver/issues/1290)) ([2284422](https://github.com/chris-yyau/busdriver/commit/2284422c3b52215be7021e0b25e75edce391b373))

## [6.4.7](https://github.com/chris-yyau/busdriver/compare/v6.4.6...v6.4.7) (2026-12-07)


### Bug Fixes

* **gate:** read quoted substitutions and quoted redirect targets correctly ([#1101](https://github.com/chris-yyau/busdriver/issues/1101)) ([#1262](https://github.com/chris-yyau/busdriver/issues/1262)) ([8a28d70](https://github.com/chris-yyau/busdriver/commit/8a28d701142701e45ae523016d8d22c48765a170))

## [6.4.6](https://github.com/chris-yyau/busdriver/compare/v6.4.5...v6.4.6) (2026-12-07)


### Bug Fixes

* **gate:** fold case in cmdword program names for APFS ([#1247](https://github.com/chris-yyau/busdriver/issues/1247)) ([#1268](https://github.com/chris-yyau/busdriver/issues/1268)) ([83a43fd](https://github.com/chris-yyau/busdriver/commit/83a43fd25d30cc8b436bfbc1bc7221987d373072)), closes [#1196](https://github.com/chris-yyau/busdriver/issues/1196)

## [6.4.5](https://github.com/chris-yyau/busdriver/compare/v6.4.4...v6.4.5) (2026-12-07)


### Bug Fixes

* **dispatch:** refuse a TMPDIR inside the checkout on every lane ([#1228](https://github.com/chris-yyau/busdriver/issues/1228)) ([#1271](https://github.com/chris-yyau/busdriver/issues/1271)) ([32e8910](https://github.com/chris-yyau/busdriver/commit/32e8910755f5c85f4325056044f53c98ac3e3d07)), closes [#1223](https://github.com/chris-yyau/busdriver/issues/1223)

## [6.4.4](https://github.com/chris-yyau/busdriver/compare/v6.4.3...v6.4.4) (2026-12-06)


### Bug Fixes

* **grok:** count an escaped spelling of the review profile name ([#1234](https://github.com/chris-yyau/busdriver/issues/1234)) ([#1263](https://github.com/chris-yyau/busdriver/issues/1263)) ([758a3cf](https://github.com/chris-yyau/busdriver/commit/758a3cfccd0522470926143e6af61f088c63b230))

## [6.4.3](https://github.com/chris-yyau/busdriver/compare/v6.4.2...v6.4.3) (2026-12-06)


### Bug Fixes

* **dispatch:** keep saved answers private to the operator ([#1223](https://github.com/chris-yyau/busdriver/issues/1223)) ([#1256](https://github.com/chris-yyau/busdriver/issues/1256)) ([8ea5d57](https://github.com/chris-yyau/busdriver/commit/8ea5d5748c10f696f8753e7b6aa91b9d98d0bfa1)), closes [#1250](https://github.com/chris-yyau/busdriver/issues/1250) [#1250](https://github.com/chris-yyau/busdriver/issues/1250)

## [6.4.2](https://github.com/chris-yyau/busdriver/compare/v6.4.1...v6.4.2) (2026-12-05)


### Bug Fixes

* **gate:** fold executable and script names as APFS looks them up ([#1196](https://github.com/chris-yyau/busdriver/issues/1196)) ([#1246](https://github.com/chris-yyau/busdriver/issues/1246)) ([7d37738](https://github.com/chris-yyau/busdriver/commit/7d3773809b86249419fc7a1939bd3b0aa62df072)), closes [#1219](https://github.com/chris-yyau/busdriver/issues/1219) [#1239](https://github.com/chris-yyau/busdriver/issues/1239) [#1219](https://github.com/chris-yyau/busdriver/issues/1219)

## [6.4.1](https://github.com/chris-yyau/busdriver/compare/v6.4.0...v6.4.1) (2026-12-05)


### Bug Fixes

* **pr-grind:** keep completion fences clear of the careful-guard truncate prompt ([#1236](https://github.com/chris-yyau/busdriver/issues/1236)) ([#1244](https://github.com/chris-yyau/busdriver/issues/1244)) ([2dfb2c0](https://github.com/chris-yyau/busdriver/commit/2dfb2c0d82f9ce270d2b65374707100f956309bc))

# [6.4.0](https://github.com/chris-yyau/busdriver/compare/v6.3.1...v6.4.0) (2026-12-05)


### Features

* **brainstorming:** dispatch grok, codex and agy in three roles on every run ([#1238](https://github.com/chris-yyau/busdriver/issues/1238)) ([006a595](https://github.com/chris-yyau/busdriver/commit/006a5958bfdb92a88fadaf0cb4da5ec0f39eceec)), closes [#1221](https://github.com/chris-yyau/busdriver/issues/1221) [#1222](https://github.com/chris-yyau/busdriver/issues/1222) [#854](https://github.com/chris-yyau/busdriver/issues/854) [#1221](https://github.com/chris-yyau/busdriver/issues/1221) [#1227](https://github.com/chris-yyau/busdriver/issues/1227)

## [6.3.1](https://github.com/chris-yyau/busdriver/compare/v6.3.0...v6.3.1) (2026-12-05)


### Bug Fixes

* **grok:** deny the temp roots to the review sandbox ([#1235](https://github.com/chris-yyau/busdriver/issues/1235)) ([ba214ac](https://github.com/chris-yyau/busdriver/commit/ba214ac84dd3242c3e12d5ce8e95b09687ea49bb)), closes [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1232](https://github.com/chris-yyau/busdriver/issues/1232) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1232](https://github.com/chris-yyau/busdriver/issues/1232) [#1232](https://github.com/chris-yyau/busdriver/issues/1232) [#1229](https://github.com/chris-yyau/busdriver/issues/1229) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1233](https://github.com/chris-yyau/busdriver/issues/1233) [#1227](https://github.com/chris-yyau/busdriver/issues/1227) [#1227](https://github.com/chris-yyau/busdriver/issues/1227)

# [6.3.0](https://github.com/chris-yyau/busdriver/compare/v6.2.0...v6.3.0) (2026-12-03)


### Features

* **orchestrator:** route design work by page type ([#1230](https://github.com/chris-yyau/busdriver/issues/1230)) ([2739796](https://github.com/chris-yyau/busdriver/commit/2739796d2215890a42110dab8c7142f63b8fa85b))

# [6.2.0](https://github.com/chris-yyau/busdriver/compare/v6.1.45...v6.2.0) (2026-12-01)


### Features

* **blueprint-review:** give each reviewer slot its own emphasis ([#1220](https://github.com/chris-yyau/busdriver/issues/1220)) ([79780ed](https://github.com/chris-yyau/busdriver/commit/79780edc2e336f7d5606fc882ecb9ae898429e87))

## [6.1.45](https://github.com/chris-yyau/busdriver/compare/v6.1.44...v6.1.45) (2026-12-01)


### Bug Fixes

* **dispatch-cli:** watch the HEAD file in the agy write check ([#1182](https://github.com/chris-yyau/busdriver/issues/1182)) ([#1218](https://github.com/chris-yyau/busdriver/issues/1218)) ([9f3fed8](https://github.com/chris-yyau/busdriver/commit/9f3fed8cbe1a5e27ce209a3b359ccc71f4289aec))

## [6.1.44](https://github.com/chris-yyau/busdriver/compare/v6.1.43...v6.1.44) (2026-11-30)


### Bug Fixes

* **gate:** pre-merge gate reads required-checks.lock from the PR base commit ([#1210](https://github.com/chris-yyau/busdriver/issues/1210)) ([#1214](https://github.com/chris-yyau/busdriver/issues/1214)) ([69f3bbf](https://github.com/chris-yyau/busdriver/commit/69f3bbf18c986386b4e11bb85cada3e3328740d0))

## [6.1.43](https://github.com/chris-yyau/busdriver/compare/v6.1.42...v6.1.43) (2026-11-30)


### Bug Fixes

* **dispatch-cli:** close ref-fingerprint gaps in the agy write check ([#1182](https://github.com/chris-yyau/busdriver/issues/1182)) ([#1216](https://github.com/chris-yyau/busdriver/issues/1216)) ([9f31525](https://github.com/chris-yyau/busdriver/commit/9f315258fb49b54d42c7fe99e98be3ba728bb255)), closes [#854](https://github.com/chris-yyau/busdriver/issues/854)

## [6.1.42](https://github.com/chris-yyau/busdriver/compare/v6.1.41...v6.1.42) (2026-11-30)


### Bug Fixes

* **gate:** limit the amend auto-pass to one literal message-only amend ([#1175](https://github.com/chris-yyau/busdriver/issues/1175)) ([#1212](https://github.com/chris-yyau/busdriver/issues/1212)) ([8a5909e](https://github.com/chris-yyau/busdriver/commit/8a5909e6ae3be02570741de58b2d8a61bb3a6e46))

## [6.1.41](https://github.com/chris-yyau/busdriver/compare/v6.1.40...v6.1.41) (2026-11-30)


### Bug Fixes

* **dispatch-cli:** reuse the agy tree snapshot on retry and survive a full disk ([#1189](https://github.com/chris-yyau/busdriver/issues/1189)) ([#1211](https://github.com/chris-yyau/busdriver/issues/1211)) ([84357d5](https://github.com/chris-yyau/busdriver/commit/84357d5ab95eb6cf00c7de87de1c20fa5176e2d3))

## [6.1.40](https://github.com/chris-yyau/busdriver/compare/v6.1.39...v6.1.40) (2026-11-30)


### Bug Fixes

* **gate:** make pr-grind-clean.local writable only by a trusted writer ([#1167](https://github.com/chris-yyau/busdriver/issues/1167)) ([#1206](https://github.com/chris-yyau/busdriver/issues/1206)) ([c17e668](https://github.com/chris-yyau/busdriver/commit/c17e6689f892604096a5e3f2a1e4e947c9f8c0eb)), closes [#1185](https://github.com/chris-yyau/busdriver/issues/1185) [release#2](https://github.com/release/issues/2)

## [6.1.39](https://github.com/chris-yyau/busdriver/compare/v6.1.38...v6.1.39) (2026-11-30)


### Bug Fixes

* **ultra-oracle:** re-check the home page and refuse foreign drafts before the upload ([#1192](https://github.com/chris-yyau/busdriver/issues/1192)) ([#1205](https://github.com/chris-yyau/busdriver/issues/1205)) ([8125c3a](https://github.com/chris-yyau/busdriver/commit/8125c3a0e57d9a519b1ded12b36eb9d65ebefe40)), closes [#1202](https://github.com/chris-yyau/busdriver/issues/1202)

## [6.1.38](https://github.com/chris-yyau/busdriver/compare/v6.1.37...v6.1.38) (2026-11-28)


### Bug Fixes

* **gate:** stop a python-named wrapper operand hiding the interpreter ([#1184](https://github.com/chris-yyau/busdriver/issues/1184)) ([#1199](https://github.com/chris-yyau/busdriver/issues/1199)) ([482da8a](https://github.com/chris-yyau/busdriver/commit/482da8a5305637bc2ebd3ccd1625e91c1a23ce40)), closes [#553](https://github.com/chris-yyau/busdriver/issues/553)

## [6.1.37](https://github.com/chris-yyau/busdriver/compare/v6.1.36...v6.1.37) (2026-11-28)


### Bug Fixes

* **ultra-oracle:** batched Chrome-child steps wait on records instead of being forbidden ([#1192](https://github.com/chris-yyau/busdriver/issues/1192)) ([#1197](https://github.com/chris-yyau/busdriver/issues/1197)) ([a159ee9](https://github.com/chris-yyau/busdriver/commit/a159ee9d6251fb3425c13599e738243cc9445b0e))

## [6.1.36](https://github.com/chris-yyau/busdriver/compare/v6.1.35...v6.1.36) (2026-11-28)


### Bug Fixes

* **gate:** match marker names case-insensitively, as APFS resolves them ([#1185](https://github.com/chris-yyau/busdriver/issues/1185)) ([#1195](https://github.com/chris-yyau/busdriver/issues/1195)) ([0782c86](https://github.com/chris-yyau/busdriver/commit/0782c86f8e40953f878fdbecfadcf67c004bceb7))

## [6.1.35](https://github.com/chris-yyau/busdriver/compare/v6.1.34...v6.1.35) (2026-11-28)


### Bug Fixes

* **dispatch-cli:** report a read-only agy dispatch that changes the checkout ([#854](https://github.com/chris-yyau/busdriver/issues/854)) ([#1177](https://github.com/chris-yyau/busdriver/issues/1177)) ([0cd1a7b](https://github.com/chris-yyau/busdriver/commit/0cd1a7baa470eaeddbfc05209702c5461c03ac67)), closes [#1182](https://github.com/chris-yyau/busdriver/issues/1182)

## [6.1.34](https://github.com/chris-yyau/busdriver/compare/v6.1.33...v6.1.34) (2026-11-27)


### Bug Fixes

* **ultra-oracle:** accept the new find result form and ToolSearch's default max_results ([#1188](https://github.com/chris-yyau/busdriver/issues/1188)) ([7c87dd4](https://github.com/chris-yyau/busdriver/commit/7c87dd4c368e24fd448c241a2453ae20df4c4e0f))

## [6.1.33](https://github.com/chris-yyau/busdriver/compare/v6.1.32...v6.1.33) (2026-11-27)


### Bug Fixes

* **hooks:** read git value options as shell words in the JS hooks ([#1173](https://github.com/chris-yyau/busdriver/issues/1173)) ([#1186](https://github.com/chris-yyau/busdriver/issues/1186)) ([28488bd](https://github.com/chris-yyau/busdriver/commit/28488bdf54102560916e5acd9d104b4a1c8c16e4))

## [6.1.32](https://github.com/chris-yyau/busdriver/compare/v6.1.31...v6.1.32) (2026-11-27)


### Bug Fixes

* **gate:** forge-guard two merge-path opt-ins and name their real escape ([#1180](https://github.com/chris-yyau/busdriver/issues/1180)) ([#1187](https://github.com/chris-yyau/busdriver/issues/1187)) ([9bf3b7f](https://github.com/chris-yyau/busdriver/commit/9bf3b7fdf239d6da72d0880572d76bd33b3e65bf)), closes [#1183](https://github.com/chris-yyau/busdriver/issues/1183)

## [6.1.31](https://github.com/chris-yyau/busdriver/compare/v6.1.30...v6.1.31) (2026-11-27)


### Bug Fixes

* **gate:** forge-guard the pre-merge skip file and its pending claim (CHR-40) ([#1178](https://github.com/chris-yyau/busdriver/issues/1178)) ([09f6f69](https://github.com/chris-yyau/busdriver/commit/09f6f698bc0b95e0f878bdd90b7d6acf732b9c30)), closes [#1167](https://github.com/chris-yyau/busdriver/issues/1167)

## [6.1.30](https://github.com/chris-yyau/busdriver/compare/v6.1.29...v6.1.30) (2026-11-27)


### Bug Fixes

* **gate:** keep busdriver state out of repos no hook has seen ([#1158](https://github.com/chris-yyau/busdriver/issues/1158)) ([#1170](https://github.com/chris-yyau/busdriver/issues/1170)) ([fc9d18c](https://github.com/chris-yyau/busdriver/commit/fc9d18cf074988a265e2fb750778e3e41cd2d391)), closes [#1147](https://github.com/chris-yyau/busdriver/issues/1147) [#1147](https://github.com/chris-yyau/busdriver/issues/1147)

## [6.1.29](https://github.com/chris-yyau/busdriver/compare/v6.1.28...v6.1.29) (2026-11-27)


### Bug Fixes

* **gate:** skip --attr-source and --shallow-file values in the git walk ([#1169](https://github.com/chris-yyau/busdriver/issues/1169)) ([#1172](https://github.com/chris-yyau/busdriver/issues/1172)) ([6840e0b](https://github.com/chris-yyau/busdriver/commit/6840e0b998f61de3347b2216dc3606b83aa531c1)), closes [#1164](https://github.com/chris-yyau/busdriver/issues/1164)

## [6.1.28](https://github.com/chris-yyau/busdriver/compare/v6.1.27...v6.1.28) (2026-11-26)


### Bug Fixes

* **gate:** anchor cross-repo Bash writes and lease per repository ([#1081](https://github.com/chris-yyau/busdriver/issues/1081)) ([#1164](https://github.com/chris-yyau/busdriver/issues/1164)) ([9f683ef](https://github.com/chris-yyau/busdriver/commit/9f683ef0c64fdf31eff2a074f21fe53f18c84f47))

## [6.1.27](https://github.com/chris-yyau/busdriver/compare/v6.1.26...v6.1.27) (2026-11-24)


### Bug Fixes

* **gate:** read a double-quoted program the way the outer shell builds it ([#1094](https://github.com/chris-yyau/busdriver/issues/1094)) ([#1163](https://github.com/chris-yyau/busdriver/issues/1163)) ([6a23ea3](https://github.com/chris-yyau/busdriver/commit/6a23ea3c78d65815e2592703446dc34f360b6ec6))

## [6.1.26](https://github.com/chris-yyau/busdriver/compare/v6.1.25...v6.1.26) (2026-11-24)


### Bug Fixes

* **pr-grind:** report a signal-killed litmus as env and keep its output ([#831](https://github.com/chris-yyau/busdriver/issues/831)) ([#1161](https://github.com/chris-yyau/busdriver/issues/1161)) ([b6256b2](https://github.com/chris-yyau/busdriver/commit/b6256b2fc746275f77461599d8c3bc47818784b7))

## [6.1.25](https://github.com/chris-yyau/busdriver/compare/v6.1.24...v6.1.25) (2026-11-24)


### Bug Fixes

* **gate:** read arithmetic by span end as a second heredoc-free cut ([#1113](https://github.com/chris-yyau/busdriver/issues/1113)) ([#1159](https://github.com/chris-yyau/busdriver/issues/1159)) ([43953af](https://github.com/chris-yyau/busdriver/commit/43953af9ed4e0fc702deec0b086ac37915cc6bb7)), closes [#1144](https://github.com/chris-yyau/busdriver/issues/1144)

## [6.1.24](https://github.com/chris-yyau/busdriver/compare/v6.1.23...v6.1.24) (2026-11-24)


### Bug Fixes

* **gates:** keep busdriver state out of user commits via info/exclude ([#1147](https://github.com/chris-yyau/busdriver/issues/1147)) ([#1157](https://github.com/chris-yyau/busdriver/issues/1157)) ([3a140b7](https://github.com/chris-yyau/busdriver/commit/3a140b7632a3e0f026ed35d1814d98164e7f203e))

## [6.1.23](https://github.com/chris-yyau/busdriver/compare/v6.1.22...v6.1.23) (2026-11-23)


### Bug Fixes

* **resolve-cli:** bound the agy version probe with a 1s kill grace ([#1155](https://github.com/chris-yyau/busdriver/issues/1155)) ([#1156](https://github.com/chris-yyau/busdriver/issues/1156)) ([c28e74d](https://github.com/chris-yyau/busdriver/commit/c28e74ddfea272c93c8b10c7ed9797f5748dd7f1))

## [6.1.22](https://github.com/chris-yyau/busdriver/compare/v6.1.21...v6.1.22) (2026-11-23)


### Bug Fixes

* **resolve-cli:** reap the perl timeout's child group on cancellation ([#832](https://github.com/chris-yyau/busdriver/issues/832)) ([#1154](https://github.com/chris-yyau/busdriver/issues/1154)) ([99644ae](https://github.com/chris-yyau/busdriver/commit/99644ae14a539c58d150b189267807d1f61c60ee))

## [6.1.21](https://github.com/chris-yyau/busdriver/compare/v6.1.20...v6.1.21) (2026-11-23)


### Bug Fixes

* **hooks:** bind the post-commit reviewed stamp to the gate's per-call claim ([#1153](https://github.com/chris-yyau/busdriver/issues/1153)) ([a25782e](https://github.com/chris-yyau/busdriver/commit/a25782e2f92aacb851baf9d93ab24f585634cf2c)), closes [#1148](https://github.com/chris-yyau/busdriver/issues/1148) [#1148](https://github.com/chris-yyau/busdriver/issues/1148) [#1148](https://github.com/chris-yyau/busdriver/issues/1148) [#1148](https://github.com/chris-yyau/busdriver/issues/1148) [#1148](https://github.com/chris-yyau/busdriver/issues/1148) [#1148](https://github.com/chris-yyau/busdriver/issues/1148)

## [6.1.20](https://github.com/chris-yyau/busdriver/compare/v6.1.19...v6.1.20) (2026-11-22)


### Performance Improvements

* **marker_ops:** partial-sort the per-doc count tail ([#1022](https://github.com/chris-yyau/busdriver/issues/1022)) ([#1151](https://github.com/chris-yyau/busdriver/issues/1151)) ([0dd9143](https://github.com/chris-yyau/busdriver/commit/0dd91438146f215cb287185430243e81a2d99726))

## [6.1.19](https://github.com/chris-yyau/busdriver/compare/v6.1.18...v6.1.19) (2026-11-22)


### Bug Fixes

* **litmus:** drop DEVELOPER_DIR in run-review-loop.sh ([#1149](https://github.com/chris-yyau/busdriver/issues/1149)) ([055068a](https://github.com/chris-yyau/busdriver/commit/055068a829528ed215bd95f8c5ab1dfea20ce8c5)), closes [#576](https://github.com/chris-yyau/busdriver/issues/576) [#325](https://github.com/chris-yyau/busdriver/issues/325)

## [6.1.18](https://github.com/chris-yyau/busdriver/compare/v6.1.17...v6.1.18) (2026-11-22)


### Bug Fixes

* **gate:** treat git worktree list as a read in the file-mod classifier ([#962](https://github.com/chris-yyau/busdriver/issues/962)) ([#1150](https://github.com/chris-yyau/busdriver/issues/1150)) ([309d803](https://github.com/chris-yyau/busdriver/commit/309d803665e96f93d1857023358006395004e4bb))

## [6.1.17](https://github.com/chris-yyau/busdriver/compare/v6.1.16...v6.1.17) (2026-11-21)


### Bug Fixes

* **gates:** correlate the post-commit litmus-skip audit by tool_use_id ([#898](https://github.com/chris-yyau/busdriver/issues/898)) ([#1146](https://github.com/chris-yyau/busdriver/issues/1146)) ([1bd5f37](https://github.com/chris-yyau/busdriver/commit/1bd5f371b6d2ac7e7b4b55df8320c14d5104138b))

## [6.1.16](https://github.com/chris-yyau/busdriver/compare/v6.1.15...v6.1.16) (2026-11-21)


### Bug Fixes

* **review:** put system directories first in the three review entry points ([#816](https://github.com/chris-yyau/busdriver/issues/816)) ([#1145](https://github.com/chris-yyau/busdriver/issues/1145)) ([da241dc](https://github.com/chris-yyau/busdriver/commit/da241dc105fe3b1ef4f79ccb2baa04ee2e912bcc)), closes [#576](https://github.com/chris-yyau/busdriver/issues/576)

## [6.1.15](https://github.com/chris-yyau/busdriver/compare/v6.1.14...v6.1.15) (2026-11-21)


### Bug Fixes

* **gate:** start no heredoc body at a newline inside ${ } ([#1113](https://github.com/chris-yyau/busdriver/issues/1113)) ([#1142](https://github.com/chris-yyau/busdriver/issues/1142)) ([0386122](https://github.com/chris-yyau/busdriver/commit/038612293d78ab04db46d564f968d2486b626ea4)), closes [#1144](https://github.com/chris-yyau/busdriver/issues/1144)

## [6.1.14](https://github.com/chris-yyau/busdriver/compare/v6.1.13...v6.1.14) (2026-11-20)


### Bug Fixes

* **review:** make child _portable_timeout trust refusals terminal ([#1141](https://github.com/chris-yyau/busdriver/issues/1141)) ([#1143](https://github.com/chris-yyau/busdriver/issues/1143)) ([3ea8bc9](https://github.com/chris-yyau/busdriver/commit/3ea8bc930af8dd48dcc7cfd684ee63df1a29297c)), closes [#815](https://github.com/chris-yyau/busdriver/issues/815) [#29-31](https://github.com/chris-yyau/busdriver/issues/29-31) [#29-31](https://github.com/chris-yyau/busdriver/issues/29-31) [#32](https://github.com/chris-yyau/busdriver/issues/32) [#4](https://github.com/chris-yyau/busdriver/issues/4)

## [6.1.13](https://github.com/chris-yyau/busdriver/compare/v6.1.12...v6.1.13) (2026-11-20)


### Bug Fixes

* **review:** make _execute_codex trust refusals terminal, not BUILTIN_FALLBACK ([#815](https://github.com/chris-yyau/busdriver/issues/815)) ([#1140](https://github.com/chris-yyau/busdriver/issues/1140)) ([2410234](https://github.com/chris-yyau/busdriver/commit/2410234b3f5984e518827e73a4e57e8a23b3b2ff)), closes [#26](https://github.com/chris-yyau/busdriver/issues/26)

## [6.1.12](https://github.com/chris-yyau/busdriver/compare/v6.1.11...v6.1.12) (2026-11-19)


### Bug Fixes

* **gate:** a case pattern spelled esac or holding $( no longer closes the subshell ([#1133](https://github.com/chris-yyau/busdriver/issues/1133)) ([#1139](https://github.com/chris-yyau/busdriver/issues/1139)) ([b242dc2](https://github.com/chris-yyau/busdriver/commit/b242dc272c14b6120c30fb49c7b389c775ef3fd2))

## [6.1.11](https://github.com/chris-yyau/busdriver/compare/v6.1.10...v6.1.11) (2026-11-19)


### Bug Fixes

* **review:** reserve the timeout kill grace inside the retry budget ([#839](https://github.com/chris-yyau/busdriver/issues/839)) ([#1138](https://github.com/chris-yyau/busdriver/issues/1138)) ([63b04cd](https://github.com/chris-yyau/busdriver/commit/63b04cd67eab4fdea53a4d46b57996716c2e00c6)), closes [#827](https://github.com/chris-yyau/busdriver/issues/827)

## [6.1.10](https://github.com/chris-yyau/busdriver/compare/v6.1.9...v6.1.10) (2026-11-19)


### Bug Fixes

* **gate:** stop marker_check's full scan at 32 KiB so it decides inside the hook deadline ([#1109](https://github.com/chris-yyau/busdriver/issues/1109)) ([#1137](https://github.com/chris-yyau/busdriver/issues/1137)) ([ff2b7b1](https://github.com/chris-yyau/busdriver/commit/ff2b7b1bc7c3bde5f92866667032a1c4f3da1aa3)), closes [#553](https://github.com/chris-yyau/busdriver/issues/553) [#1064](https://github.com/chris-yyau/busdriver/issues/1064)

## [6.1.9](https://github.com/chris-yyau/busdriver/compare/v6.1.8...v6.1.9) (2026-11-18)


### Bug Fixes

* **pr-grind:** name the cross-mode infra_failure recovery in the commit-block bail ([#928](https://github.com/chris-yyau/busdriver/issues/928)) ([#1135](https://github.com/chris-yyau/busdriver/issues/1135)) ([83d59c5](https://github.com/chris-yyau/busdriver/commit/83d59c55846fe5cd2180d57c3d617991074f90dd))

## [6.1.8](https://github.com/chris-yyau/busdriver/compare/v6.1.7...v6.1.8) (2026-11-18)


### Bug Fixes

* **gate:** a case pattern's ) no longer closes an enclosing subshell ([#1119](https://github.com/chris-yyau/busdriver/issues/1119)) ([#1130](https://github.com/chris-yyau/busdriver/issues/1130)) ([d92dae7](https://github.com/chris-yyau/busdriver/commit/d92dae7f7290d8953973e9ad8caa996e9f48805f)), closes [#1078](https://github.com/chris-yyau/busdriver/issues/1078) [#1085](https://github.com/chris-yyau/busdriver/issues/1085)

## [6.1.7](https://github.com/chris-yyau/busdriver/compare/v6.1.6...v6.1.7) (2026-11-18)


### Bug Fixes

* **pr-grind:** keep the commit-block wrapper case-free so 'hash' in free text passes ([#1075](https://github.com/chris-yyau/busdriver/issues/1075)) ([#1134](https://github.com/chris-yyau/busdriver/issues/1134)) ([1b3a0bc](https://github.com/chris-yyau/busdriver/commit/1b3a0bc6106472749c25076a2f57c8baa3db3cee))

## [6.1.6](https://github.com/chris-yyau/busdriver/compare/v6.1.5...v6.1.6) (2026-11-17)


### Bug Fixes

* **approver-gap:** a COMMENTED review no longer erases an approval ([#1127](https://github.com/chris-yyau/busdriver/issues/1127)) ([#1132](https://github.com/chris-yyau/busdriver/issues/1132)) ([9eb8c9c](https://github.com/chris-yyau/busdriver/commit/9eb8c9caf06fbb411a317f0af6b0d1117a2fdb75))

## [6.1.5](https://github.com/chris-yyau/busdriver/compare/v6.1.4...v6.1.5) (2026-11-17)


### Bug Fixes

* **ack-ledger:** accept the :rocket: Codex clean receipt ([#1129](https://github.com/chris-yyau/busdriver/issues/1129)) ([#1131](https://github.com/chris-yyau/busdriver/issues/1131)) ([096c7e2](https://github.com/chris-yyau/busdriver/commit/096c7e2d7f01d83403ba533c8aaf446641a945eb)), closes [#1118](https://github.com/chris-yyau/busdriver/issues/1118) [#1100](https://github.com/chris-yyau/busdriver/issues/1100) [#1118](https://github.com/chris-yyau/busdriver/issues/1118) [#1102](https://github.com/chris-yyau/busdriver/issues/1102)

## [6.1.4](https://github.com/chris-yyau/busdriver/compare/v6.1.3...v6.1.4) (2026-11-17)


### Bug Fixes

* **gate:** let pr-grind's approver-gap composer past the lease_slot guard ([#1078](https://github.com/chris-yyau/busdriver/issues/1078)) ([#1120](https://github.com/chris-yyau/busdriver/issues/1120)) ([1ade52b](https://github.com/chris-yyau/busdriver/commit/1ade52b1b2b14f8276de6c17d2294ee21a14148a)), closes [#776](https://github.com/chris-yyau/busdriver/issues/776) [#776](https://github.com/chris-yyau/busdriver/issues/776) [#776](https://github.com/chris-yyau/busdriver/issues/776) [#889](https://github.com/chris-yyau/busdriver/issues/889)

## [6.1.3](https://github.com/chris-yyau/busdriver/compare/v6.1.2...v6.1.3) (2026-11-16)


### Bug Fixes

* **gate:** block unreadable programs at any depth ([#1093](https://github.com/chris-yyau/busdriver/issues/1093), part 2a) ([#1124](https://github.com/chris-yyau/busdriver/issues/1124)) ([80438f7](https://github.com/chris-yyau/busdriver/commit/80438f740082866c89c99d0eb854199cc9141011)), closes [#1112](https://github.com/chris-yyau/busdriver/issues/1112)

## [6.1.2](https://github.com/chris-yyau/busdriver/compare/v6.1.1...v6.1.2) (2026-11-16)


### Bug Fixes

* **gate:** detect byte delimiters and split heredoc terminators ([#1093](https://github.com/chris-yyau/busdriver/issues/1093), part 2b) ([#1121](https://github.com/chris-yyau/busdriver/issues/1121)) ([a73b3b1](https://github.com/chris-yyau/busdriver/commit/a73b3b1ea59741035e3670a6e9657ac34968ecfc)), closes [#1113](https://github.com/chris-yyau/busdriver/issues/1113) [#1123](https://github.com/chris-yyau/busdriver/issues/1123)

## [6.1.1](https://github.com/chris-yyau/busdriver/compare/v6.1.0...v6.1.1) (2026-11-15)


### Bug Fixes

* **gate:** read commands with their heredocs cut out ([#1093](https://github.com/chris-yyau/busdriver/issues/1093), part 1) ([#1115](https://github.com/chris-yyau/busdriver/issues/1115)) ([ca05794](https://github.com/chris-yyau/busdriver/commit/ca05794f8488be2d1758dd46d64f83b1a5b64ec1)), closes [#1101](https://github.com/chris-yyau/busdriver/issues/1101) [#1112](https://github.com/chris-yyau/busdriver/issues/1112) [#1113](https://github.com/chris-yyau/busdriver/issues/1113)

# [6.1.0](https://github.com/chris-yyau/busdriver/compare/v6.0.5...v6.1.0) (2026-11-15)


### Features

* **pr-grind:** waive Kody's unlicensed skip on documentation-only Cursor-bot PRs (ADR 0064) ([#1106](https://github.com/chris-yyau/busdriver/issues/1106)) ([b18756c](https://github.com/chris-yyau/busdriver/commit/b18756cb8fd87a7ccff14ef8e054943bfec3fddd)), closes [#1114](https://github.com/chris-yyau/busdriver/issues/1114)

## [6.0.5](https://github.com/chris-yyau/busdriver/compare/v6.0.4...v6.0.5) (2026-11-14)


### Bug Fixes

* **blueprint-review:** never defer a confirmed HIGH by category ([#1098](https://github.com/chris-yyau/busdriver/issues/1098)) ([#1110](https://github.com/chris-yyau/busdriver/issues/1110)) ([ae26bf8](https://github.com/chris-yyau/busdriver/commit/ae26bf8e4b8a674ecb4a40cb4f762cae98bb683d)), closes [#656](https://github.com/chris-yyau/busdriver/issues/656)

## [6.0.4](https://github.com/chris-yyau/busdriver/compare/v6.0.3...v6.0.4) (2026-11-13)


### Bug Fixes

* **gate:** bound the scans that ran the pre-implementation hook past its deadline ([#1095](https://github.com/chris-yyau/busdriver/issues/1095)) ([#1108](https://github.com/chris-yyau/busdriver/issues/1108)) ([8ed5c82](https://github.com/chris-yyau/busdriver/commit/8ed5c8202a2ddd019d85e8165a0927a76d9bba90)), closes [#553](https://github.com/chris-yyau/busdriver/issues/553) [#1085](https://github.com/chris-yyau/busdriver/issues/1085)

## [6.0.3](https://github.com/chris-yyau/busdriver/compare/v6.0.2...v6.0.3) (2026-11-13)


### Bug Fixes

* **gate:** read substitution bodies and comments the way bash does ([#1085](https://github.com/chris-yyau/busdriver/issues/1085), part 2) ([#1104](https://github.com/chris-yyau/busdriver/issues/1104)) ([04ec93a](https://github.com/chris-yyau/busdriver/commit/04ec93ac45bcb3f26cace8dfaec615f69f5cda8b)), closes [#1093](https://github.com/chris-yyau/busdriver/issues/1093) [#1094](https://github.com/chris-yyau/busdriver/issues/1094) [#1095](https://github.com/chris-yyau/busdriver/issues/1095)

## [6.0.2](https://github.com/chris-yyau/busdriver/compare/v6.0.1...v6.0.2) (2026-11-13)


### Bug Fixes

* **ack-ledger:** clean Codex receipts no longer veto the summary-form ack ([#1103](https://github.com/chris-yyau/busdriver/issues/1103)) ([2845fa7](https://github.com/chris-yyau/busdriver/commit/2845fa7f23bbdef54044202d33b7deb6b0c2ea48)), closes [#1100](https://github.com/chris-yyau/busdriver/issues/1100) [#1102](https://github.com/chris-yyau/busdriver/issues/1102)

## [6.0.1](https://github.com/chris-yyau/busdriver/compare/v6.0.0...v6.0.1) (2026-11-12)


### Bug Fixes

* **shipping-merge-watch:** exit early when a kicked PR goes BEHIND ([#1099](https://github.com/chris-yyau/busdriver/issues/1099)) ([#1100](https://github.com/chris-yyau/busdriver/issues/1100)) ([cb3983b](https://github.com/chris-yyau/busdriver/commit/cb3983ba4ae8174dd45cfb7c33bfd8dc90b3d21a)), closes [#986](https://github.com/chris-yyau/busdriver/issues/986)

# [6.0.0](https://github.com/chris-yyau/busdriver/compare/v5.0.1...v6.0.0) (2026-11-10)


* refactor(council)!: merge ultimate-council into ultra-council (ADR 0063) ([#1092](https://github.com/chris-yyau/busdriver/issues/1092)) ([577d932](https://github.com/chris-yyau/busdriver/commit/577d932441d510c6fd763b4640feb670c4301eed))


### BREAKING CHANGES

* /ultimate-council is removed; use /ultra-council.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>

## [5.0.1](https://github.com/chris-yyau/busdriver/compare/v5.0.0...v5.0.1) (2026-11-10)


### Bug Fixes

* **cost-tracker:** price each turn by model id at current list prices ([#1090](https://github.com/chris-yyau/busdriver/issues/1090)) ([a3af7a5](https://github.com/chris-yyau/busdriver/commit/a3af7a5c6efeb33b7258aa85f4a10cb261542462))

# [5.0.0](https://github.com/chris-yyau/busdriver/compare/v4.0.2...v5.0.0) (2026-11-10)


* refactor(agents)!: trim to 7 agents and 22 commands (ADR 0062) ([#1089](https://github.com/chris-yyau/busdriver/issues/1089)) ([d293973](https://github.com/chris-yyau/busdriver/commit/d293973f806bce8ab401b4b3d1e4c71edc08baa9)), closes [#1088](https://github.com/chris-yyau/busdriver/issues/1088)


### BREAKING CHANGES

* the deleted agents and slash commands are no longer
shipped. Restore any with
git checkout pre-trim-agents-2026-11-10 -- <path>.

## [4.0.2](https://github.com/chris-yyau/busdriver/compare/v4.0.1...v4.0.2) (2026-11-09)


### Bug Fixes

* **ultra-oracle:** poll j-home for the model button before reporting pro-unavailable ([#1086](https://github.com/chris-yyau/busdriver/issues/1086)) ([#1087](https://github.com/chris-yyau/busdriver/issues/1087)) ([f174c31](https://github.com/chris-yyau/busdriver/commit/f174c312a077f4185853c74e1ae9d66326c3024e))

## [4.0.1](https://github.com/chris-yyau/busdriver/compare/v4.0.0...v4.0.1) (2026-11-09)


### Bug Fixes

* **gate:** read case arms and backtick escapes in substitution bodies ([#1063](https://github.com/chris-yyau/busdriver/issues/1063)) ([#1083](https://github.com/chris-yyau/busdriver/issues/1083)) ([366de8e](https://github.com/chris-yyau/busdriver/commit/366de8e1f80f9a369c1738096f7b66912f4a2858))

# [4.0.0](https://github.com/chris-yyau/busdriver/compare/v3.0.23...v4.0.0) (2026-11-08)


* feat(ultra-oracle)!: consult ChatGPT Pro through Claude-in-Chrome; withdraw the oracle CLI ([#1082](https://github.com/chris-yyau/busdriver/issues/1082)) ([989d87c](https://github.com/chris-yyau/busdriver/commit/989d87c92668228a9265a469c06c983eb1697d15)), closes [#803](https://github.com/chris-yyau/busdriver/issues/803) [#458](https://github.com/chris-yyau/busdriver/issues/458)


### BREAKING CHANGES

* the oracle CLI is no longer used. The consult runs only
on macOS with Chrome and the Claude-in-Chrome extension connected, and
is skipped:unavailable elsewhere. A timeout cap under 120 s is an error.
The ultraOracle keys model, browserModelStrategy, chromeProfileDir,
cookiePath, remoteHost, remoteToken, hideWindow, attachRunning and
attachProfileDir are no longer read, and ULTRA_ORACLE_TEST_NO_LOCK is
gone. Spec: docs/specs/2026-11-01-ultraoracle-chrome-transport-design.md.

Deviations from the plan (recorded in ADR 0061):
- Split into two commits (litmus size ceiling): this one flips the
  consult and retires the old one; the next deletes the dead code.
  Task 15's test-ultra-oracle.sh range deletion ships here, with the
  code it covered; the preflight suite and its duration row ship with
  Task 17, which deletes the preflight script.
- The wrapper's FAILED [...] glob allows the new " — <hint>" suffix.
- The advisory suite waits 30 s for .rc, not 10 s.
- background-nonblocking layer 1c probes the consult core's process
  group (core.pid); probing the claude child passed without set -m.
- Five ULTRA_ORACLE_TEST_NO_LOCK lines removed, not two; HOME_SAVE
  dropped (unused).
- The lock recovery line no longer names pgrep -fl oracle; lock (f) and
  the timing suite assert it.
- The arbiter and nonblocking suites refuse an empty mktemp before
  arming a pkill -f trap.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>

* refactor(ultra-oracle): delete the oracle-CLI transport

Nothing has called it since the consult moved to Claude-in-Chrome. This
removes _ultra_oracle_consult_cli with the oracle invocation, its
hung/salvage heuristics, the attach preflight hook-up, the attach and
remote-host lock keys and the ULTRA_ORACLE_TEST_NO_LOCK bypass.
scripts/lib/ultra-oracle.sh goes from about 1460 lines to 158.

The preflight script and its suite are deleted in the next task.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>

* feat(ultra-oracle): drop the oracle config keys and name any that remain

The ultraOracle namespace keeps only timeoutCapSeconds and the surface
switches. A removed key still present in USER config is named once on
stderr and in .hint, by key name only. The attach preflight is deleted.

Deviations from the plan (recorded in ADR 0061):
- The preflight suite and its shell-test-durations row are deleted here,
  with the script (moved from Task 15).
- The notice reads the config with /usr/bin/jq, like the rest of the
  Chrome transport, not jq from PATH.
- Four more config-test assertions on the model and strategy getters
  (the malformed and empty config cases) are deleted; the plan listed
  only the first four.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>

* test(ultra-oracle): count a zombie hook as reaped in the launch suite

On Linux a KILLed orphan is reparented to a subreaper and stays a
zombie until that ancestor reaps it, and kill -0 succeeds on a zombie.
The suite read the hook as alive and failed both group-KILL checks on
UM every time, while the Mac (launchd reaps at once) passed. alive()
now also asks ps for the process state and treats Z as gone. A live
process still reads as alive (checked on UM).

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>

* feat(ultra-oracle): print the consult's notice on success from every wrapper

An ok consult can carry an archive, tab-cleanup or legacy-keys notice.
Every success branch now prints it as one NOTE: line: on stdout after
the verdict where the wrapper prints one, on stderr where stdout is a
captured status token. The blueprint banner shows the §6 hint instead
of naming the oracle CLI.

Deviations from the plan (recorded in ADR 0061):
- The note suite resets the user config before the tab-cleanup case, so
  the legacy-keys notice from the case before it does not carry over.
- The note suite and the new status-line assertion use if/else rather
  than A && B || C.
- The note suite joins the required Chrome-transport lint step.

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>

* docs(ultra-oracle): describe the Chrome transport and drop the oracle setup

The skills no longer tell the operator to install or configure oracle.
The caller timeout contract is cap + 90 s, with setup inside the cap,
and the post-upgrade operator steps are listed once in the ultraoracle
skill.

Deviations from the plan (recorded in ADR 0061):
- commands/ultimate-council.md, blueprint-review's opening paragraph and
  council's dispatch paragraph still named "the `oracle` CLI's ChatGPT
  Pro browser engine", a phrasing the plan's grep did not match; all
  three now name the Chrome transport.
- The one "detached oracle worker" sat inside the replaced sentence, so
  the later "such a worker" became "such a backgrounded consult".

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>

* test(ultra-oracle): sweep the tree for oracle CLI calls and removed keys

Fails if anything outside the history dirs invokes the oracle CLI,
probes for it, or reads a removed ultraOracle key, and if
LAUNCH_WAIT_SECONDS appears in any ADR but the two amended ones. Both
patterns are proven to fire against a scratch repo.

Deviations from the plan (recorded in ADR 0061):
- Word ends are spelled ([^A-Za-z0-9_]|$) instead of \b: the macOS
  regcomp behind git grep -E has no \b, so the plan's key pattern could
  never fire there (its own scratch-repo check caught it).
- if/else rather than A && B || C, as in the note suite.
- Two stale comments go with it: consult-run's stderr no longer carries

## [3.0.23](https://github.com/chris-yyau/busdriver/compare/v3.0.22...v3.0.23) (2026-10-31)


### Bug Fixes

* **gate:** let the indirection probe read function headers ([#1073](https://github.com/chris-yyau/busdriver/issues/1073)) ([#1074](https://github.com/chris-yyau/busdriver/issues/1074)) ([d23ef42](https://github.com/chris-yyau/busdriver/commit/d23ef426c3ed124b66b25dfe8cb6763c289ae62a))

## [3.0.22](https://github.com/chris-yyau/busdriver/compare/v3.0.21...v3.0.22) (2026-10-30)


### Bug Fixes

* **gate:** anchor reserved words at a shell-word start, not \b ([#825](https://github.com/chris-yyau/busdriver/issues/825)) ([#1072](https://github.com/chris-yyau/busdriver/issues/1072)) ([96f4c4d](https://github.com/chris-yyau/busdriver/commit/96f4c4d99bb8efbe22baf312754876b3807fbf79))

## [3.0.21](https://github.com/chris-yyau/busdriver/compare/v3.0.20...v3.0.21) (2026-10-30)


### Bug Fixes

* claim mutex and fresh-dir locks with os.mkdir, not mkdir(1) ([#1047](https://github.com/chris-yyau/busdriver/issues/1047)) ([#1071](https://github.com/chris-yyau/busdriver/issues/1071)) ([2bf7cf3](https://github.com/chris-yyau/busdriver/commit/2bf7cf325ab1617b67e1d06966fa826d97888d02)), closes [#1](https://github.com/chris-yyau/busdriver/issues/1)

## [3.0.20](https://github.com/chris-yyau/busdriver/compare/v3.0.19...v3.0.20) (2026-10-30)


### Bug Fixes

* **pr-grind:** run the pre-commit gate before the dispatcher commits ([#1065](https://github.com/chris-yyau/busdriver/issues/1065)) ([#1069](https://github.com/chris-yyau/busdriver/issues/1069)) ([f734769](https://github.com/chris-yyau/busdriver/commit/f734769cefd33ac42284b3078e87912978f63d9c)), closes [#852](https://github.com/chris-yyau/busdriver/issues/852) [#685](https://github.com/chris-yyau/busdriver/issues/685)

## [3.0.19](https://github.com/chris-yyau/busdriver/compare/v3.0.18...v3.0.19) (2026-10-30)


### Bug Fixes

* **gate:** match bash's writable tables by word, not BASH_CMDS[ ([#1068](https://github.com/chris-yyau/busdriver/issues/1068)) ([#1070](https://github.com/chris-yyau/busdriver/issues/1070)) ([e65b2ba](https://github.com/chris-yyau/busdriver/commit/e65b2ba8bd4fd438e88f2a5736d8469536848d40)), closes [#1055](https://github.com/chris-yyau/busdriver/issues/1055) [#1066](https://github.com/chris-yyau/busdriver/issues/1066)

## [3.0.18](https://github.com/chris-yyau/busdriver/compare/v3.0.17...v3.0.18) (2026-10-29)


### Bug Fixes

* **gate:** treat zsh's writable command tables as indirection ([#1055](https://github.com/chris-yyau/busdriver/issues/1055)) ([#1067](https://github.com/chris-yyau/busdriver/issues/1067)) ([7e3ac8e](https://github.com/chris-yyau/busdriver/commit/7e3ac8ebb3d0ec2deec2135b5aeded33cb49a840))

## [3.0.17](https://github.com/chris-yyau/busdriver/compare/v3.0.16...v3.0.17) (2026-10-29)


### Bug Fixes

* **gate:** read a nested program's escaped $ the way bash does ([#1051](https://github.com/chris-yyau/busdriver/issues/1051)) ([#1061](https://github.com/chris-yyau/busdriver/issues/1061)) ([9dd27f2](https://github.com/chris-yyau/busdriver/commit/9dd27f2d2dd77408d0802f22db15b37e49c9dd4e)), closes [#1043](https://github.com/chris-yyau/busdriver/issues/1043) [1043/#1048](https://github.com/chris-yyau/busdriver/issues/1048) [#1048](https://github.com/chris-yyau/busdriver/issues/1048) [#1043](https://github.com/chris-yyau/busdriver/issues/1043) [#1043](https://github.com/chris-yyau/busdriver/issues/1043)

## [3.0.16](https://github.com/chris-yyau/busdriver/compare/v3.0.15...v3.0.16) (2026-10-29)


### Bug Fixes

* **pr-grind:** keep Kody stale when its findings could not be posted ([#1059](https://github.com/chris-yyau/busdriver/issues/1059)) ([#1060](https://github.com/chris-yyau/busdriver/issues/1060)) ([e2b1ea4](https://github.com/chris-yyau/busdriver/commit/e2b1ea4fe5c63f475733affde49005f617878484))

## [3.0.15](https://github.com/chris-yyau/busdriver/compare/v3.0.14...v3.0.15) (2026-10-29)


### Bug Fixes

* **gate:** read only the introducer line for NAME() in a stdin-program heredoc command ([#1052](https://github.com/chris-yyau/busdriver/issues/1052)) ([#1058](https://github.com/chris-yyau/busdriver/issues/1058)) ([57c4f04](https://github.com/chris-yyau/busdriver/commit/57c4f045d3ab0851837f7a4e157815586ff61b10))

## [3.0.14](https://github.com/chris-yyau/busdriver/compare/v3.0.13...v3.0.14) (2026-10-29)


### Bug Fixes

* **marker_check:** close helper-guard executor bypasses (GHSA-mpjr-v52g-cj7x) ([#1056](https://github.com/chris-yyau/busdriver/issues/1056)) ([a0943c9](https://github.com/chris-yyau/busdriver/commit/a0943c9e45e187d4cdbea95f92a4ddb6d8daf3d0))

## [3.0.13](https://github.com/chris-yyau/busdriver/compare/v3.0.12...v3.0.13) (2026-10-28)


### Bug Fixes

* **gate:** read an escaped $ before a quote as a literal dollar ([#1048](https://github.com/chris-yyau/busdriver/issues/1048)) ([#1050](https://github.com/chris-yyau/busdriver/issues/1050)) ([01c8f13](https://github.com/chris-yyau/busdriver/commit/01c8f133c11542f491d14dd31c5e0f5f588be26a)), closes [#1051](https://github.com/chris-yyau/busdriver/issues/1051)

## [3.0.12](https://github.com/chris-yyau/busdriver/compare/v3.0.11...v3.0.12) (2026-10-27)


### Bug Fixes

* make the shell suites pass on ubuntu-26.04, including an atomic --continue lock ([#1000](https://github.com/chris-yyau/busdriver/issues/1000)) ([#1045](https://github.com/chris-yyau/busdriver/issues/1045)) ([45ea945](https://github.com/chris-yyau/busdriver/commit/45ea945dbe59fdfb7c2fc20c275eb892b2bdc1ae))

## [3.0.11](https://github.com/chris-yyau/busdriver/compare/v3.0.10...v3.0.11) (2026-10-27)


### Bug Fixes

* **gate:** read an escaped quote inside $'…' as data ([#1043](https://github.com/chris-yyau/busdriver/issues/1043)) ([#1046](https://github.com/chris-yyau/busdriver/issues/1046)) ([dfe288a](https://github.com/chris-yyau/busdriver/commit/dfe288ae5277a281e718a5dc93b9e66b84e8d674))

## [3.0.10](https://github.com/chris-yyau/busdriver/compare/v3.0.9...v3.0.10) (2026-10-27)


### Bug Fixes

* **review:** record [#803](https://github.com/chris-yyau/busdriver/issues/803) as the closure of the session-env residual ([#570](https://github.com/chris-yyau/busdriver/issues/570)) ([#1044](https://github.com/chris-yyau/busdriver/issues/1044)) ([c9ccea7](https://github.com/chris-yyau/busdriver/commit/c9ccea76c496ffd239bfa2c457059e259bcba405)), closes [#325](https://github.com/chris-yyau/busdriver/issues/325)

## [3.0.9](https://github.com/chris-yyau/busdriver/compare/v3.0.8...v3.0.9) (2026-10-27)


### Bug Fixes

* **marker_check:** read quoted command-substitution bodies ([#1013](https://github.com/chris-yyau/busdriver/issues/1013)) ([#1038](https://github.com/chris-yyau/busdriver/issues/1038)) ([3fc6b41](https://github.com/chris-yyau/busdriver/commit/3fc6b41dd60214b880fe0d53935eb6eba3fd8de0)), closes [#x](https://github.com/chris-yyau/busdriver/issues/x) [#hi](https://github.com/chris-yyau/busdriver/issues/hi) [#1039](https://github.com/chris-yyau/busdriver/issues/1039)

## [3.0.8](https://github.com/chris-yyau/busdriver/compare/v3.0.7...v3.0.8) (2026-10-27)


### Bug Fixes

* **pre-commit:** refuse a Bash call that commits and runs the review loop ([#887](https://github.com/chris-yyau/busdriver/issues/887)) ([#1042](https://github.com/chris-yyau/busdriver/issues/1042)) ([90143be](https://github.com/chris-yyau/busdriver/commit/90143be74e83c7367eddc968f1200007b52cae12))

## [3.0.7](https://github.com/chris-yyau/busdriver/compare/v3.0.6...v3.0.7) (2026-10-26)


### Bug Fixes

* **codex-retrigger:** ignore a security review pending on another commit ([#1021](https://github.com/chris-yyau/busdriver/issues/1021)) ([#1041](https://github.com/chris-yyau/busdriver/issues/1041)) ([3f8ba3b](https://github.com/chris-yyau/busdriver/commit/3f8ba3b4270f1328a6735b76e1fad27cd033e6e2))

## [3.0.6](https://github.com/chris-yyau/busdriver/compare/v3.0.5...v3.0.6) (2026-10-26)


### Bug Fixes

* **litmus:** resolve the PR backstop's claude through the trusted resolver ([#896](https://github.com/chris-yyau/busdriver/issues/896)) ([#1040](https://github.com/chris-yyau/busdriver/issues/1040)) ([44285d8](https://github.com/chris-yyau/busdriver/commit/44285d82c098dbf73183ba8d4f2ebc6be84d1ec8)), closes [#789](https://github.com/chris-yyau/busdriver/issues/789)

## [3.0.5](https://github.com/chris-yyau/busdriver/compare/v3.0.4...v3.0.5) (2026-10-26)


### Bug Fixes

* **gates:** block when the hook payload has no absolute cwd ([#912](https://github.com/chris-yyau/busdriver/issues/912)) ([#1037](https://github.com/chris-yyau/busdriver/issues/1037)) ([31c9bd2](https://github.com/chris-yyau/busdriver/commit/31c9bd2fc365b7543f19a90188b5bbddc05600c7))

## [3.0.4](https://github.com/chris-yyau/busdriver/compare/v3.0.3...v3.0.4) (2026-10-25)


### Bug Fixes

* **litmus:** say when a codex timeout may be a hung app-server ([#1024](https://github.com/chris-yyau/busdriver/issues/1024)) ([#1036](https://github.com/chris-yyau/busdriver/issues/1036)) ([6ef7c17](https://github.com/chris-yyau/busdriver/commit/6ef7c1737f90daee6a1ef1791a22feb8c1d1aabc)), closes [#803](https://github.com/chris-yyau/busdriver/issues/803) [#800](https://github.com/chris-yyau/busdriver/issues/800) [#803](https://github.com/chris-yyau/busdriver/issues/803)

## [3.0.3](https://github.com/chris-yyau/busdriver/compare/v3.0.2...v3.0.3) (2026-10-25)


### Bug Fixes

* **pr-grind:** wrap the grind commit body at 100 bytes ([#888](https://github.com/chris-yyau/busdriver/issues/888)) ([#1029](https://github.com/chris-yyau/busdriver/issues/1029)) ([353aab6](https://github.com/chris-yyau/busdriver/commit/353aab6600ac263ffd5d247ff2dca7f0a0bc1d87))

## [3.0.2](https://github.com/chris-yyau/busdriver/compare/v3.0.1...v3.0.2) (2026-10-25)


### Bug Fixes

* **marker_check:** keep literal quoted spans whole in the $(...) flatten ([#889](https://github.com/chris-yyau/busdriver/issues/889)) ([#1030](https://github.com/chris-yyau/busdriver/issues/1030)) ([5939b19](https://github.com/chris-yyau/busdriver/commit/5939b19104394531073d0d9cba107f34a7568c73))

## [3.0.1](https://github.com/chris-yyau/busdriver/compare/v3.0.0...v3.0.1) (2026-10-25)


### Bug Fixes

* **dispatch-cli:** pin /bin/bash -p and close the bash 3.2 checkout-pin fail-open ([#1033](https://github.com/chris-yyau/busdriver/issues/1033)) ([65afd2b](https://github.com/chris-yyau/busdriver/commit/65afd2b9c6c3d7082884af1045b964ce2d1d0cca)), closes [#803](https://github.com/chris-yyau/busdriver/issues/803)

# [3.0.0](https://github.com/chris-yyau/busdriver/compare/v2.11.13...v3.0.0) (2026-10-25)


* feat(dispatch-cli)!: withdraw pi (ADR 0060) ([#1028](https://github.com/chris-yyau/busdriver/issues/1028)) ([33e740a](https://github.com/chris-yyau/busdriver/commit/33e740a826e6ccb52b53b8c8c0ccdd16d6b77f1d))


### BREAKING CHANGES

* --cli pi-read and --cli pi are refused with a migration message.

Co-Authored-By: Claude Opus 5.5 (1M context) <noreply@anthropic.com>

* refactor(resolve-cli): remove the pi-read model reader and its slash grammar (ADR 0060)

Co-Authored-By: Claude Opus 5.5 (1M context) <noreply@anthropic.com>

* fix(hooks): point the read-size advisory at CodeGraph/Explore instead of pi (ADR 0060)

Co-Authored-By: Claude Opus 5.5 (1M context) <noreply@anthropic.com>

* docs: drop pi-read from the read rule, README and dispatch/prose skills (ADR 0060)

Co-Authored-By: Claude Opus 5.5 (1M context) <noreply@anthropic.com>

* test: assert no pi-read lane code remains (ADR 0060)

Co-Authored-By: Claude Opus 5.5 (1M context) <noreply@anthropic.com>

* docs(adr): withdraw pi per ADR 0060; mark ADRs 0034/0042/0052 superseded

Co-Authored-By: Claude Opus 5.5 (1M context) <noreply@anthropic.com>

* docs(plans): mark the pi-replacement program and 0827 items 7b/10 withdrawn (ADR 0060)

Co-Authored-By: Claude Opus 5.5 (1M context) <noreply@anthropic.com>

* docs(plans): print only account emails in the pi OAuth revoke step (ADR 0060)

Co-Authored-By: Claude Opus 5.5 (1M context) <noreply@anthropic.com>

## [2.11.13](https://github.com/chris-yyau/busdriver/compare/v2.11.12...v2.11.13) (2026-10-25)


### Bug Fixes

* **pr-grind:** drain the spent clean marker once its merge lands ([#842](https://github.com/chris-yyau/busdriver/issues/842)) ([#1026](https://github.com/chris-yyau/busdriver/issues/1026)) ([65173f6](https://github.com/chris-yyau/busdriver/commit/65173f6e4ab5c95ec59d75df53cad4486f179436))

## [2.11.12](https://github.com/chris-yyau/busdriver/compare/v2.11.11...v2.11.12) (2026-10-24)


### Bug Fixes

* **design-gate:** arm a Bash call's design-doc edits by effect, not spelling ([#921](https://github.com/chris-yyau/busdriver/issues/921)) ([#1017](https://github.com/chris-yyau/busdriver/issues/1017)) ([48eae3f](https://github.com/chris-yyau/busdriver/commit/48eae3f6890f43ba0a90a6298d3bfe5ab41d1332))

## [2.11.11](https://github.com/chris-yyau/busdriver/compare/v2.11.10...v2.11.11) (2026-10-24)


### Bug Fixes

* **hooks:** drop matcher-group description keys from hooks.json ([#1019](https://github.com/chris-yyau/busdriver/issues/1019)) ([1ea5314](https://github.com/chris-yyau/busdriver/commit/1ea5314be6d28dcaa9e35a5dd3f7c4fd57e6a1e1))

## [2.11.10](https://github.com/chris-yyau/busdriver/compare/v2.11.9...v2.11.10) (2026-10-23)


### Bug Fixes

* **pr-grind:** drop the tee pipe from the envelope wrapper's branch check ([#889](https://github.com/chris-yyau/busdriver/issues/889)) ([#1018](https://github.com/chris-yyau/busdriver/issues/1018)) ([14bfe89](https://github.com/chris-yyau/busdriver/commit/14bfe8960551b49fc2fc12b135af8f093744a115)), closes [#935](https://github.com/chris-yyau/busdriver/issues/935)

## [2.11.9](https://github.com/chris-yyau/busdriver/compare/v2.11.8...v2.11.9) (2026-10-23)


### Bug Fixes

* **marker_check:** keep && inside [[ ]] in the conditional ([#947](https://github.com/chris-yyau/busdriver/issues/947)) ([#1016](https://github.com/chris-yyau/busdriver/issues/1016)) ([ff3b398](https://github.com/chris-yyau/busdriver/commit/ff3b398447f1404763c56370a23d1d66d8652d58)), closes [#889](https://github.com/chris-yyau/busdriver/issues/889)

## [2.11.8](https://github.com/chris-yyau/busdriver/compare/v2.11.7...v2.11.8) (2026-10-23)


### Bug Fixes

* **marker_check:** read a case pattern `|` as an alternation, not a pipe ([#776](https://github.com/chris-yyau/busdriver/issues/776)) ([#1011](https://github.com/chris-yyau/busdriver/issues/1011)) ([cca91a7](https://github.com/chris-yyau/busdriver/commit/cca91a7798a6bdaec30448a9318ae41df722b32d)), closes [#519](https://github.com/chris-yyau/busdriver/issues/519)

## [2.11.7](https://github.com/chris-yyau/busdriver/compare/v2.11.6...v2.11.7) (2026-10-23)


### Bug Fixes

* **shipping-kick:** stop kicking BEHIND PRs the cloud agent cannot update ([#986](https://github.com/chris-yyau/busdriver/issues/986)) ([#999](https://github.com/chris-yyau/busdriver/issues/999)) ([abf2da9](https://github.com/chris-yyau/busdriver/commit/abf2da9314f319df2aa577db47c8d169f9bd7aff))

## [2.11.6](https://github.com/chris-yyau/busdriver/compare/v2.11.5...v2.11.6) (2026-10-23)


### Bug Fixes

* **design-marker:** list every pending doc with its real count; drain a doc in one run ([#1006](https://github.com/chris-yyau/busdriver/issues/1006)) ([bae1c27](https://github.com/chris-yyau/busdriver/commit/bae1c27700d17f8d570df25a87de3a4d6f46661f)), closes [#886](https://github.com/chris-yyau/busdriver/issues/886) [#868](https://github.com/chris-yyau/busdriver/issues/868) [#868](https://github.com/chris-yyau/busdriver/issues/868) [#886](https://github.com/chris-yyau/busdriver/issues/886) [#868](https://github.com/chris-yyau/busdriver/issues/868) [#886](https://github.com/chris-yyau/busdriver/issues/886) [#886](https://github.com/chris-yyau/busdriver/issues/886)

## [2.11.5](https://github.com/chris-yyau/busdriver/compare/v2.11.4...v2.11.5) (2026-10-23)


### Bug Fixes

* **integrity:** keep stderr out of the --check bytecode verdicts ([#1004](https://github.com/chris-yyau/busdriver/issues/1004)) ([79bd686](https://github.com/chris-yyau/busdriver/commit/79bd68697d9ea7e37111cfa73827b6e001455b40)), closes [#865](https://github.com/chris-yyau/busdriver/issues/865) [#742](https://github.com/chris-yyau/busdriver/issues/742) [#865](https://github.com/chris-yyau/busdriver/issues/865)

## [2.11.4](https://github.com/chris-yyau/busdriver/compare/v2.11.3...v2.11.4) (2026-10-23)


### Bug Fixes

* **brainstorming:** isolate Step 5.6 oracle prompt and verdict per run ([#975](https://github.com/chris-yyau/busdriver/issues/975)) ([#987](https://github.com/chris-yyau/busdriver/issues/987)) ([8895115](https://github.com/chris-yyau/busdriver/commit/8895115ff6c750de862d645d7611a34e44dac0a3))

## [2.11.3](https://github.com/chris-yyau/busdriver/compare/v2.11.2...v2.11.3) (2026-10-22)


### Bug Fixes

* **harness-audit:** stop crediting invalid exec-form suggest-compact paths ([#873](https://github.com/chris-yyau/busdriver/issues/873)) ([#1002](https://github.com/chris-yyau/busdriver/issues/1002)) ([003af6a](https://github.com/chris-yyau/busdriver/commit/003af6acd2a76a141844155e557599fd5d77e870)), closes [#871](https://github.com/chris-yyau/busdriver/issues/871)

## [2.11.2](https://github.com/chris-yyau/busdriver/compare/v2.11.1...v2.11.2) (2026-10-21)


### Bug Fixes

* **pr-grind:** don't nudge Codex into a running review; re-justify the await cap ([#830](https://github.com/chris-yyau/busdriver/issues/830), [#867](https://github.com/chris-yyau/busdriver/issues/867)) ([#995](https://github.com/chris-yyau/busdriver/issues/995)) ([7cc55ba](https://github.com/chris-yyau/busdriver/commit/7cc55ba612f558aba800c296d8d7d00e7892da66)), closes [#818](https://github.com/chris-yyau/busdriver/issues/818)

## [2.11.1](https://github.com/chris-yyau/busdriver/compare/v2.11.0...v2.11.1) (2026-10-20)


### Bug Fixes

* **ack-ledger:** read Codex's review-summary state comment as Tier G ([#992](https://github.com/chris-yyau/busdriver/issues/992)) ([#993](https://github.com/chris-yyau/busdriver/issues/993)) ([d49db1a](https://github.com/chris-yyau/busdriver/commit/d49db1a282531e82dfd5f3974ced96c7b83b6ead)), closes [#984](https://github.com/chris-yyau/busdriver/issues/984)

# [2.11.0](https://github.com/chris-yyau/busdriver/compare/v2.10.1...v2.11.0) (2026-10-20)


### Features

* **pr-grind:** Kodus replaces Cubic, CodeRabbit and Greptile via ack Tier K (ADR 0058) ([#984](https://github.com/chris-yyau/busdriver/issues/984)) ([976ec96](https://github.com/chris-yyau/busdriver/commit/976ec96ca512e9848dd27d1c4ba10fb2457e8c79)), closes [busdriver#989](https://github.com/busdriver/issues/989)

## [2.10.1](https://github.com/chris-yyau/busdriver/compare/v2.10.0...v2.10.1) (2026-10-18)


### Bug Fixes

* **ack-ledger:** stop a trailing Codex Security Review from masking the Tier G verdict ([#904](https://github.com/chris-yyau/busdriver/issues/904)) ([#983](https://github.com/chris-yyau/busdriver/issues/983)) ([969b0f6](https://github.com/chris-yyau/busdriver/commit/969b0f63eee97fdcfd60d32e1d279ad894702e4c)), closes [446/#447](https://github.com/chris-yyau/busdriver/issues/447) [#979](https://github.com/chris-yyau/busdriver/issues/979) [#967](https://github.com/chris-yyau/busdriver/issues/967) [#979](https://github.com/chris-yyau/busdriver/issues/979) [#979](https://github.com/chris-yyau/busdriver/issues/979)

# [2.10.0](https://github.com/chris-yyau/busdriver/compare/v2.9.13...v2.10.0) (2026-10-16)


### Features

* **blueprint-review:** continue a stopped review without resetting it ([#948](https://github.com/chris-yyau/busdriver/issues/948)) ([#977](https://github.com/chris-yyau/busdriver/issues/977)) ([f3e8a3e](https://github.com/chris-yyau/busdriver/commit/f3e8a3ed8f65f3f5cfe10d832d0a67b171973289))

## [2.9.13](https://github.com/chris-yyau/busdriver/compare/v2.9.12...v2.9.13) (2026-10-16)


### Bug Fixes

* **blueprint-review:** checkpoint the arbiter prompt before the UltraOracle wait ([#547](https://github.com/chris-yyau/busdriver/issues/547)) ([#981](https://github.com/chris-yyau/busdriver/issues/981)) ([0966f1e](https://github.com/chris-yyau/busdriver/commit/0966f1e1354074e82f0077682b7cb3fc1704bafd))

## [2.9.12](https://github.com/chris-yyau/busdriver/compare/v2.9.11...v2.9.12) (2026-10-16)


### Bug Fixes

* **ack-ledger:** skip Codex's leading receipt marker before the Tier G match ([#979](https://github.com/chris-yyau/busdriver/issues/979)) ([#980](https://github.com/chris-yyau/busdriver/issues/980)) ([b89829e](https://github.com/chris-yyau/busdriver/commit/b89829e49a709c9e3ec79ece9280df609b866e3c))

## [2.9.11](https://github.com/chris-yyau/busdriver/compare/v2.9.10...v2.9.11) (2026-10-15)


### Bug Fixes

* **pr-grind:** treat a stalled worker kill as a re-dispatch, not an operator stop ([#558](https://github.com/chris-yyau/busdriver/issues/558)) ([#976](https://github.com/chris-yyau/busdriver/issues/976)) ([61488d8](https://github.com/chris-yyau/busdriver/commit/61488d86d10f63d2418cdc767bbac107c40f8055))

## [2.9.10](https://github.com/chris-yyau/busdriver/compare/v2.9.9...v2.9.10) (2026-10-15)


### Bug Fixes

* **brainstorming:** resolve the ultra-oracle wrapper and carry the design in a file ([#885](https://github.com/chris-yyau/busdriver/issues/885)) ([#911](https://github.com/chris-yyau/busdriver/issues/911)) ([4434584](https://github.com/chris-yyau/busdriver/commit/4434584450c286e69984e4836f7ee13626ded436)), closes [#885-only](https://github.com/chris-yyau/busdriver/issues/885-only) [#821](https://github.com/chris-yyau/busdriver/issues/821)

## [2.9.9](https://github.com/chris-yyau/busdriver/compare/v2.9.8...v2.9.9) (2026-10-15)


### Bug Fixes

* **litmus:** cap enrichment context without a SIGPIPE-prone pipeline ([#876](https://github.com/chris-yyau/busdriver/issues/876)) ([#910](https://github.com/chris-yyau/busdriver/issues/910)) ([eb40c5c](https://github.com/chris-yyau/busdriver/commit/eb40c5c09bf029a2f6dcdfca2e367fe963367fd7))

## [2.9.8](https://github.com/chris-yyau/busdriver/compare/v2.9.7...v2.9.8) (2026-10-14)


### Bug Fixes

* **grok:** skip the session-token check for a model with its own key ([#971](https://github.com/chris-yyau/busdriver/issues/971)) ([1d3e372](https://github.com/chris-yyau/busdriver/commit/1d3e372ceea788ba7adce7e0c4f84be7051831cc)), closes [#882](https://github.com/chris-yyau/busdriver/issues/882) [#970](https://github.com/chris-yyau/busdriver/issues/970) [#970](https://github.com/chris-yyau/busdriver/issues/970)

## [2.9.7](https://github.com/chris-yyau/busdriver/compare/v2.9.6...v2.9.7) (2026-10-14)


### Bug Fixes

* **dispatch-cli:** renew or refuse an expiring grok login before review ([#882](https://github.com/chris-yyau/busdriver/issues/882)) ([#969](https://github.com/chris-yyau/busdriver/issues/969)) ([a8d6bc5](https://github.com/chris-yyau/busdriver/commit/a8d6bc5d9607d040135bb22050b2c54f3c6e7ef3))

## [2.9.6](https://github.com/chris-yyau/busdriver/compare/v2.9.5...v2.9.6) (2026-10-14)


### Bug Fixes

* **resolve-cli:** find the grok children when sourced from zsh ([#914](https://github.com/chris-yyau/busdriver/issues/914)) ([#966](https://github.com/chris-yyau/busdriver/issues/966)) ([53da431](https://github.com/chris-yyau/busdriver/commit/53da431e79fe5a521b2a579c99983ae535bf1a3e))

## [2.9.5](https://github.com/chris-yyau/busdriver/compare/v2.9.4...v2.9.5) (2026-10-14)


### Bug Fixes

* **tests:** clear inherited git repository env in two fixtures ([#961](https://github.com/chris-yyau/busdriver/issues/961)) ([#965](https://github.com/chris-yyau/busdriver/issues/965)) ([d0b3f89](https://github.com/chris-yyau/busdriver/commit/d0b3f89419d69d4db9ab2954901d2e8d406d45be)), closes [#890](https://github.com/chris-yyau/busdriver/issues/890) [#890](https://github.com/chris-yyau/busdriver/issues/890) [#890](https://github.com/chris-yyau/busdriver/issues/890)

## [2.9.4](https://github.com/chris-yyau/busdriver/compare/v2.9.3...v2.9.4) (2026-10-14)


### Bug Fixes

* **needs-shipping:** structured agent config makes the import walk incomplete ([#950](https://github.com/chris-yyau/busdriver/issues/950)) ([#964](https://github.com/chris-yyau/busdriver/issues/964)) ([4b335fb](https://github.com/chris-yyau/busdriver/commit/4b335fb7bef6421818069ccc740c516cb93e604e))

## [2.9.3](https://github.com/chris-yyau/busdriver/compare/v2.9.2...v2.9.3) (2026-10-14)


### Bug Fixes

* **dispatch:** restore grok Hindsight pages after 0.8.1 and skip the Claude Mem summary ([#963](https://github.com/chris-yyau/busdriver/issues/963)) ([bedbf08](https://github.com/chris-yyau/busdriver/commit/bedbf08c6a35d4959472c05a6deaf39e88578943)), closes [vectorize-io/hindsight#5514](https://github.com/vectorize-io/hindsight/issues/5514) [thedotmack/claude-mem#4736](https://github.com/thedotmack/claude-mem/issues/4736) [#4734](https://github.com/chris-yyau/busdriver/issues/4734)

## [2.9.2](https://github.com/chris-yyau/busdriver/compare/v2.9.1...v2.9.2) (2026-10-13)


### Bug Fixes

* **dispatch:** pipe the grok prompt instead of redirecting a HOME file ([#956](https://github.com/chris-yyau/busdriver/issues/956)) ([#959](https://github.com/chris-yyau/busdriver/issues/959)) ([da82a57](https://github.com/chris-yyau/busdriver/commit/da82a57b198a83bb1dc5fd1a1246172f7a45f9dd))

## [2.9.1](https://github.com/chris-yyau/busdriver/compare/v2.9.0...v2.9.1) (2026-10-13)


### Bug Fixes

* **gates:** refuse a skip file whose mtime cannot be read ([#960](https://github.com/chris-yyau/busdriver/issues/960)) ([2bb6474](https://github.com/chris-yyau/busdriver/commit/2bb647453510cb8c605dc1ad58f2f352616459e1)), closes [#946](https://github.com/chris-yyau/busdriver/issues/946)

# [2.9.0](https://github.com/chris-yyau/busdriver/compare/v2.8.0...v2.9.0) (2026-10-12)


### Features

* **dispatch-cli:** give dispatched grok read-only Claude Mem and Hindsight context ([#953](https://github.com/chris-yyau/busdriver/issues/953)) ([e0c6df0](https://github.com/chris-yyau/busdriver/commit/e0c6df0b3b44b4e9b278dc2c79ef140cdc864600)), closes [vectorize-io/hindsight#5467](https://github.com/vectorize-io/hindsight/issues/5467)

# [2.8.0](https://github.com/chris-yyau/busdriver/compare/v2.7.0...v2.8.0) (2026-10-12)


### Features

* **pr-grind:** watch a kicked PR until Shipping merges it ([#957](https://github.com/chris-yyau/busdriver/issues/957)) ([0e022d3](https://github.com/chris-yyau/busdriver/commit/0e022d34e884363e536b6f3e1367407d4f920338))

# [2.7.0](https://github.com/chris-yyau/busdriver/compare/v2.6.5...v2.7.0) (2026-10-12)


### Features

* **needs-shipping:** treat files imported by agent config as agent config ([#936](https://github.com/chris-yyau/busdriver/issues/936)) ([#951](https://github.com/chris-yyau/busdriver/issues/951)) ([4e11c63](https://github.com/chris-yyau/busdriver/commit/4e11c635c0ae554ff7578f16dedc45fd16cfdb1c))

## [2.6.5](https://github.com/chris-yyau/busdriver/compare/v2.6.4...v2.6.5) (2026-10-11)


### Bug Fixes

* **pr-grind:** check PR_NUMBER without a pipe in the bd890 wrapper ([#944](https://github.com/chris-yyau/busdriver/issues/944)) ([3a1775f](https://github.com/chris-yyau/busdriver/commit/3a1775fffb8f73d9e404ee6aab08f183e8e2d627)), closes [#935](https://github.com/chris-yyau/busdriver/issues/935) [#935](https://github.com/chris-yyau/busdriver/issues/935)

## [2.6.4](https://github.com/chris-yyau/busdriver/compare/v2.6.3...v2.6.4) (2026-10-11)


### Bug Fixes

* **dispatch:** keep memory reads, drop useless writes for read-only CLIs ([#941](https://github.com/chris-yyau/busdriver/issues/941)) ([0a22887](https://github.com/chris-yyau/busdriver/commit/0a228879d139902b62c90cdcd8f0d13c35519b42)), closes [vectorize-io/hindsight#5467](https://github.com/vectorize-io/hindsight/issues/5467)

## [2.6.3](https://github.com/chris-yyau/busdriver/compare/v2.6.2...v2.6.3) (2026-10-10)


### Bug Fixes

* **shipping:** keep a bare verify- skill dir so it blocks the kick ([#942](https://github.com/chris-yyau/busdriver/issues/942)) ([2794512](https://github.com/chris-yyau/busdriver/commit/279451274fd4e229f6603a4eea9de38d5ca00ef5)), closes [#940](https://github.com/chris-yyau/busdriver/issues/940)

## [2.6.2](https://github.com/chris-yyau/busdriver/compare/v2.6.1...v2.6.2) (2026-10-10)


### Bug Fixes

* **agy:** name the stream rung's guard workspace after the checkout ([#939](https://github.com/chris-yyau/busdriver/issues/939)) ([d57d9b9](https://github.com/chris-yyau/busdriver/commit/d57d9b9f80a0e1be157510bb76b9fd89068b1cc0)), closes [#932](https://github.com/chris-yyau/busdriver/issues/932)

## [2.6.1](https://github.com/chris-yyau/busdriver/compare/v2.6.0...v2.6.1) (2026-10-10)


### Bug Fixes

* **shipping:** bound gh calls with timeouts and drop stray gh env vars ([#937](https://github.com/chris-yyau/busdriver/issues/937)) ([2791a5b](https://github.com/chris-yyau/busdriver/commit/2791a5b9feb2c9ca93a464c36b3a1b1e81b1d770)), closes [#933](https://github.com/chris-yyau/busdriver/issues/933) [#929](https://github.com/chris-yyau/busdriver/issues/929)

# [2.6.0](https://github.com/chris-yyau/busdriver/compare/v2.5.3...v2.6.0) (2026-10-10)


### Features

* **pr-grind:** auto-kick Cursor cloud Shipping at Ready for Shipping ([#929](https://github.com/chris-yyau/busdriver/issues/929)) ([#933](https://github.com/chris-yyau/busdriver/issues/933)) ([867c57a](https://github.com/chris-yyau/busdriver/commit/867c57aca559adc02471c8e926747433f33db75f))

## [2.5.3](https://github.com/chris-yyau/busdriver/compare/v2.5.2...v2.5.3) (2026-10-10)


### Bug Fixes

* **dispatch-cli:** guard readonly agy; keep reviewer Hindsight read-only ([#934](https://github.com/chris-yyau/busdriver/issues/934)) ([119f484](https://github.com/chris-yyau/busdriver/commit/119f48436819891007068d9c22e8beaff0b59d90)), closes [#932](https://github.com/chris-yyau/busdriver/issues/932)

## [2.5.2](https://github.com/chris-yyau/busdriver/compare/v2.5.1...v2.5.2) (2026-10-09)


### Bug Fixes

* **litmus:** stage the codex prompt through a checked file on both arms ([#930](https://github.com/chris-yyau/busdriver/issues/930)) ([080b8a6](https://github.com/chris-yyau/busdriver/commit/080b8a611a4ae1b0f758604f42a772fa360f4d66)), closes [#928](https://github.com/chris-yyau/busdriver/issues/928) [#931](https://github.com/chris-yyau/busdriver/issues/931) [#928](https://github.com/chris-yyau/busdriver/issues/928) [#931](https://github.com/chris-yyau/busdriver/issues/931) [#931](https://github.com/chris-yyau/busdriver/issues/931)

## [2.5.1](https://github.com/chris-yyau/busdriver/compare/v2.5.0...v2.5.1) (2026-10-08)


### Bug Fixes

* **dispatcher:** pin the PR push destination and add manual push-bail recovery ([#890](https://github.com/chris-yyau/busdriver/issues/890)) ([#926](https://github.com/chris-yyau/busdriver/issues/926)) ([277f103](https://github.com/chris-yyau/busdriver/commit/277f103be5853e589f1c242e20553d1a20f6a6a4))

# [2.5.0](https://github.com/chris-yyau/busdriver/compare/v2.4.1...v2.5.0) (2026-10-07)


### Features

* **pr-grind:** route opted-in repos to Cursor Cloud Shipping (ADR 0054) ([#925](https://github.com/chris-yyau/busdriver/issues/925)) ([4e7205c](https://github.com/chris-yyau/busdriver/commit/4e7205c89bfdd4a501927f06f74479dd7ccf0d95))

## [2.4.1](https://github.com/chris-yyau/busdriver/compare/v2.4.0...v2.4.1) (2026-10-06)


### Bug Fixes

* **review:** disable Hindsight hooks for agy review dispatches ([#920](https://github.com/chris-yyau/busdriver/issues/920)) ([f29c722](https://github.com/chris-yyau/busdriver/commit/f29c722c9e3e5a0c41f8e9f5b07641fb34afe26f))

# [2.4.0](https://github.com/chris-yyau/busdriver/compare/v2.3.0...v2.4.0) (2026-10-05)


### Features

* **pi-read:** pi-read on Antigravity — access-token-only OAuth projection (ADR 0052) ([#916](https://github.com/chris-yyau/busdriver/issues/916)) ([6c76043](https://github.com/chris-yyau/busdriver/commit/6c760432cff5a2d43b7458c482edc9ceeaef42d0))

# [2.3.0](https://github.com/chris-yyau/busdriver/compare/v2.2.10...v2.3.0) (2026-10-03)


### Features

* **skills:** restate goal and problem before proposing or resuming ([#913](https://github.com/chris-yyau/busdriver/issues/913)) ([f0fdefd](https://github.com/chris-yyau/busdriver/commit/f0fdefdb2dfbba85fdfaafa50b6995206c9888e4))

## [2.2.10](https://github.com/chris-yyau/busdriver/compare/v2.2.9...v2.2.10) (2026-10-01)


### Bug Fixes

* **grok:** make the sandbox preflight's /** companion rule platform-aware ([#907](https://github.com/chris-yyau/busdriver/issues/907)) ([#909](https://github.com/chris-yyau/busdriver/issues/909)) ([90f3dc5](https://github.com/chris-yyau/busdriver/commit/90f3dc5c5fe8f05e27023025d4c6371b87f94830))

## [2.2.9](https://github.com/chris-yyau/busdriver/compare/v2.2.8...v2.2.9) (2026-09-30)


### Bug Fixes

* **review:** strip NUL from the ELF shebang read in _review_dispatch_path ([#906](https://github.com/chris-yyau/busdriver/issues/906)) ([#908](https://github.com/chris-yyau/busdriver/issues/908)) ([6a03523](https://github.com/chris-yyau/busdriver/commit/6a03523284b9e4b60527bd405fb9544d355c46aa))

## [2.2.8](https://github.com/chris-yyau/busdriver/compare/v2.2.7...v2.2.8) (2026-09-30)


### Bug Fixes

* **litmus:** tear down the Codex broker a review started ([#901](https://github.com/chris-yyau/busdriver/issues/901)) ([#902](https://github.com/chris-yyau/busdriver/issues/902)) ([1d48338](https://github.com/chris-yyau/busdriver/commit/1d48338128209806531da64668b4d5a51b9d2681)), closes [#803](https://github.com/chris-yyau/busdriver/issues/803)

## [2.2.7](https://github.com/chris-yyau/busdriver/compare/v2.2.6...v2.2.7) (2026-09-28)


### Bug Fixes

* **gates:** emit hookSpecificOutput.permissionDecision alongside the legacy block ([#899](https://github.com/chris-yyau/busdriver/issues/899)) ([7d7a578](https://github.com/chris-yyau/busdriver/commit/7d7a57837c16d14de3167e13b44b75fcd1cbb73d))

## [2.2.6](https://github.com/chris-yyau/busdriver/compare/v2.2.5...v2.2.6) (2026-09-27)


### Bug Fixes

* **gates:** pre-commit Gate 1 consumes a pinned design lease ([#852](https://github.com/chris-yyau/busdriver/issues/852)) ([#895](https://github.com/chris-yyau/busdriver/issues/895)) ([93ff404](https://github.com/chris-yyau/busdriver/commit/93ff404caf9d18ef8be856dafce9fac84f91b8c5))

## [2.2.5](https://github.com/chris-yyau/busdriver/compare/v2.2.4...v2.2.5) (2026-09-25)


### Bug Fixes

* **pr-grind:** drop --comments from the gh pr view comment fetch ([#881](https://github.com/chris-yyau/busdriver/issues/881)) ([#894](https://github.com/chris-yyau/busdriver/issues/894)) ([f9fe12e](https://github.com/chris-yyau/busdriver/commit/f9fe12e9516502f54fbdec063e3e0ef011db9278))

## [2.2.4](https://github.com/chris-yyau/busdriver/compare/v2.2.3...v2.2.4) (2026-09-25)


### Bug Fixes

* **blueprint-review:** runner-written receipt, per-lens canaries and runner closure ([#840](https://github.com/chris-yyau/busdriver/issues/840)) ([#892](https://github.com/chris-yyau/busdriver/issues/892)) ([be15d1b](https://github.com/chris-yyau/busdriver/commit/be15d1b09c29817083b77eaadf9370a8696721ab))

## [2.2.3](https://github.com/chris-yyau/busdriver/compare/v2.2.2...v2.2.3) (2026-09-20)


### Bug Fixes

* **ack-ledger:** Codex usage-limit notice must not stale the ack ledger ([#879](https://github.com/chris-yyau/busdriver/issues/879)) ([fa99ef8](https://github.com/chris-yyau/busdriver/commit/fa99ef8bbf29d949b3683feac9107f47fc67ac1b)), closes [690/#693](https://github.com/chris-yyau/busdriver/issues/693) [#338](https://github.com/chris-yyau/busdriver/issues/338) [#351](https://github.com/chris-yyau/busdriver/issues/351)

## [2.2.2](https://github.com/chris-yyau/busdriver/compare/v2.2.1...v2.2.2) (2026-09-19)


### Bug Fixes

* **marker_check:** flatten command substitutions before the helper walk ([#802](https://github.com/chris-yyau/busdriver/issues/802) slice 2) ([#872](https://github.com/chris-yyau/busdriver/issues/872)) ([f78282d](https://github.com/chris-yyau/busdriver/commit/f78282d8dab0317ec211af50f4dd829a3c08afe8)), closes [#869](https://github.com/chris-yyau/busdriver/issues/869)

## [2.2.1](https://github.com/chris-yyau/busdriver/compare/v2.2.0...v2.2.1) (2026-09-19)


### Bug Fixes

* **gates:** correct ref-ff diagnostic for cd-scoped alias candidates ([#838](https://github.com/chris-yyau/busdriver/issues/838)) ([#858](https://github.com/chris-yyau/busdriver/issues/858)) ([75d965d](https://github.com/chris-yyau/busdriver/commit/75d965d089f98ae6e0f5ea69d10a3e53bea9cfaf)), closes [#874](https://github.com/chris-yyau/busdriver/issues/874)

# [2.2.0](https://github.com/chris-yyau/busdriver/compare/v2.1.23...v2.2.0) (2026-09-19)


### Features

* **ack-ledger:** opt-in TypeSafe/Jev union classifier for non-review status descriptions ([#870](https://github.com/chris-yyau/busdriver/issues/870)) ([f81b45b](https://github.com/chris-yyau/busdriver/commit/f81b45b59c48cd6491cecb30601edaa5bcb7457c)), closes [#709](https://github.com/chris-yyau/busdriver/issues/709) [#325](https://github.com/chris-yyau/busdriver/issues/325) [#325](https://github.com/chris-yyau/busdriver/issues/325)

## [2.1.23](https://github.com/chris-yyau/busdriver/compare/v2.1.22...v2.1.23) (2026-09-18)


### Bug Fixes

* **harness-audit:** fail closed on unparseable suggest-compact shell registrations ([#871](https://github.com/chris-yyau/busdriver/issues/871)) ([b5021ec](https://github.com/chris-yyau/busdriver/commit/b5021ecab4adf5ac02c6999c1a59516f24c26b8b))

## [2.1.22](https://github.com/chris-yyau/busdriver/compare/v2.1.21...v2.1.22) (2026-09-18)


### Bug Fixes

* **marker_check:** charge class-expansion probes against command budgets ([#802](https://github.com/chris-yyau/busdriver/issues/802)) ([#869](https://github.com/chris-yyau/busdriver/issues/869)) ([3f41f49](https://github.com/chris-yyau/busdriver/commit/3f41f49926b6330554e3d32563ab119ee4f27293)), closes [#813](https://github.com/chris-yyau/busdriver/issues/813)

## [2.1.21](https://github.com/chris-yyau/busdriver/compare/v2.1.20...v2.1.21) (2026-09-18)


### Bug Fixes

* **litmus:** follow codex config for reasoning tier, drop the 600s cap premise ([#866](https://github.com/chris-yyau/busdriver/issues/866)) ([de17579](https://github.com/chris-yyau/busdriver/commit/de175793114e80326f50384bf0e2faff56b7cbcf)), closes [#325](https://github.com/chris-yyau/busdriver/issues/325) [#864](https://github.com/chris-yyau/busdriver/issues/864) [#368](https://github.com/chris-yyau/busdriver/issues/368) [#864](https://github.com/chris-yyau/busdriver/issues/864)

## [2.1.20](https://github.com/chris-yyau/busdriver/compare/v2.1.19...v2.1.20) (2026-09-15)


### Bug Fixes

* **litmus:** retain cross-class findings through merger dedup ([#844](https://github.com/chris-yyau/busdriver/issues/844)) ([#856](https://github.com/chris-yyau/busdriver/issues/856)) ([d4d3afe](https://github.com/chris-yyau/busdriver/commit/d4d3afece07ef2d40134138c607f4431a755561a))

## [2.1.19](https://github.com/chris-yyau/busdriver/compare/v2.1.18...v2.1.19) (2026-09-14)


### Bug Fixes

* **agy:** deliver oversized review prompts over agy stream-json stdin ([#840](https://github.com/chris-yyau/busdriver/issues/840)) ([#855](https://github.com/chris-yyau/busdriver/issues/855)) ([3bb1614](https://github.com/chris-yyau/busdriver/commit/3bb16144679f61ab9090ab00751f31739891fbc9)), closes [#803](https://github.com/chris-yyau/busdriver/issues/803) [#823](https://github.com/chris-yyau/busdriver/issues/823) [#803](https://github.com/chris-yyau/busdriver/issues/803)

## [2.1.18](https://github.com/chris-yyau/busdriver/compare/v2.1.17...v2.1.18) (2026-09-11)


### Bug Fixes

* **ci:** raise commitlint job timeout to match validate ([#853](https://github.com/chris-yyau/busdriver/issues/853)) ([1a917f6](https://github.com/chris-yyau/busdriver/commit/1a917f659dc42f410accbf3b5d153487d4a68a80)), closes [#829](https://github.com/chris-yyau/busdriver/issues/829)

## [2.1.17](https://github.com/chris-yyau/busdriver/compare/v2.1.16...v2.1.17) (2026-09-10)


### Bug Fixes

* **blueprint-review:** portable reviewer timeout test and budget docs ([#848](https://github.com/chris-yyau/busdriver/issues/848)) ([#849](https://github.com/chris-yyau/busdriver/issues/849)) ([f4ec419](https://github.com/chris-yyau/busdriver/commit/f4ec4195085a750e81100e530694081e20713616))

## [2.1.16](https://github.com/chris-yyau/busdriver/compare/v2.1.15...v2.1.16) (2026-09-08)


### Bug Fixes

* **oracle:** add browser model strategy ([#845](https://github.com/chris-yyau/busdriver/issues/845)) ([902f956](https://github.com/chris-yyau/busdriver/commit/902f956fb240d7acdd46fcc31abeb181db76998c))

## [2.1.15](https://github.com/chris-yyau/busdriver/compare/v2.1.14...v2.1.15) (2026-09-07)


### Bug Fixes

* **litmus:** refuse empty-diff merge PASS-MERGE launder ([#782](https://github.com/chris-yyau/busdriver/issues/782)) ([#841](https://github.com/chris-yyau/busdriver/issues/841)) ([de05c34](https://github.com/chris-yyau/busdriver/commit/de05c34325d38fa62eeb5d6ef6ea2dc2da969605)), closes [#576](https://github.com/chris-yyau/busdriver/issues/576) [#576](https://github.com/chris-yyau/busdriver/issues/576) [#576](https://github.com/chris-yyau/busdriver/issues/576) [#622](https://github.com/chris-yyau/busdriver/issues/622) [#96](https://github.com/chris-yyau/busdriver/issues/96)

## [2.1.14](https://github.com/chris-yyau/busdriver/compare/v2.1.13...v2.1.14) (2026-09-05)


### Bug Fixes

* **litmus:** bound the PR backstop retry sequence to one budget ([#823](https://github.com/chris-yyau/busdriver/issues/823)) ([#827](https://github.com/chris-yyau/busdriver/issues/827)) ([ddd2765](https://github.com/chris-yyau/busdriver/commit/ddd2765d0191c68520cbeb131c345b37733d4954)), closes [#368](https://github.com/chris-yyau/busdriver/issues/368) [#325](https://github.com/chris-yyau/busdriver/issues/325)

## [2.1.13](https://github.com/chris-yyau/busdriver/compare/v2.1.12...v2.1.13) (2026-09-04)


### Bug Fixes

* **litmus:** carry PR-mode review verdicts across loop runs ([#811](https://github.com/chris-yyau/busdriver/issues/811)) ([#828](https://github.com/chris-yyau/busdriver/issues/828)) ([ebdd67f](https://github.com/chris-yyau/busdriver/commit/ebdd67f470fc09a0a5c708725944cb9435fa73c0)), closes [#325](https://github.com/chris-yyau/busdriver/issues/325) [#325](https://github.com/chris-yyau/busdriver/issues/325) [#325](https://github.com/chris-yyau/busdriver/issues/325)

## [2.1.12](https://github.com/chris-yyau/busdriver/compare/v2.1.11...v2.1.12) (2026-09-04)


### Bug Fixes

* **gate:** an empty array literal is not a function definition ([#813](https://github.com/chris-yyau/busdriver/issues/813)) ([#818](https://github.com/chris-yyau/busdriver/issues/818)) ([6135e89](https://github.com/chris-yyau/busdriver/commit/6135e8918425722d801b3d9e3d664f520f5e0176)), closes [#573-class](https://github.com/chris-yyau/busdriver/issues/573-class) [#821](https://github.com/chris-yyau/busdriver/issues/821)

## [2.1.11](https://github.com/chris-yyau/busdriver/compare/v2.1.10...v2.1.11) (2026-09-04)


### Bug Fixes

* **hooks:** resolve alias candidates against a literal git -C ([#812](https://github.com/chris-yyau/busdriver/issues/812)) ([#820](https://github.com/chris-yyau/busdriver/issues/820)) ([e661023](https://github.com/chris-yyau/busdriver/commit/e66102322d14cc45f4a8bc782c56dcfdf6b9d75d))

## [2.1.10](https://github.com/chris-yyau/busdriver/compare/v2.1.9...v2.1.10) (2026-09-04)


### Bug Fixes

* **review:** close the shadowable-environment class in the trusted review chain ([#803](https://github.com/chris-yyau/busdriver/issues/803)) ([#810](https://github.com/chris-yyau/busdriver/issues/810)) ([bdb9b77](https://github.com/chris-yyau/busdriver/commit/bdb9b7769d93ce081159cf7a344377d213341c62)), closes [811/#813](https://github.com/chris-yyau/busdriver/issues/813) [#325](https://github.com/chris-yyau/busdriver/issues/325) [#368](https://github.com/chris-yyau/busdriver/issues/368) [#817](https://github.com/chris-yyau/busdriver/issues/817) [#548](https://github.com/chris-yyau/busdriver/issues/548)

## [2.1.9](https://github.com/chris-yyau/busdriver/compare/v2.1.8...v2.1.9) (2026-08-31)


### Bug Fixes

* **litmus:** classify empty droid escalation as no-output ([#804](https://github.com/chris-yyau/busdriver/issues/804)) ([#806](https://github.com/chris-yyau/busdriver/issues/806)) ([e6dce80](https://github.com/chris-yyau/busdriver/commit/e6dce80e9124115c8e122efc6fb0beca639aea29))

## [2.1.8](https://github.com/chris-yyau/busdriver/compare/v2.1.7...v2.1.8) (2026-08-31)


### Bug Fixes

* **gate:** fail closed on an unresolved command word in both gate layers ([#553](https://github.com/chris-yyau/busdriver/issues/553)) ([#805](https://github.com/chris-yyau/busdriver/issues/805)) ([3381499](https://github.com/chris-yyau/busdriver/commit/33814991cd6bac023d7544e2465c0cce601397c2))

## [2.1.7](https://github.com/chris-yyau/busdriver/compare/v2.1.6...v2.1.7) (2026-08-31)


### Bug Fixes

* **integrity:** refuse unvalidated __pycache__ bytecode ([#797](https://github.com/chris-yyau/busdriver/issues/797)) ([#799](https://github.com/chris-yyau/busdriver/issues/799)) ([33690be](https://github.com/chris-yyau/busdriver/commit/33690be362311a73a1d4f9d71060e291186566a2))

## [2.1.6](https://github.com/chris-yyau/busdriver/compare/v2.1.5...v2.1.6) (2026-08-30)


### Bug Fixes

* **hooks:** gate fast-forwards of protected refs to unreviewed content ([#779](https://github.com/chris-yyau/busdriver/issues/779)) ([#801](https://github.com/chris-yyau/busdriver/issues/801)) ([26545b0](https://github.com/chris-yyau/busdriver/commit/26545b03c43e3ac1f03958864e90fba2024c4387)), closes [#777](https://github.com/chris-yyau/busdriver/issues/777)

## [2.1.5](https://github.com/chris-yyau/busdriver/compare/v2.1.4...v2.1.5) (2026-08-30)


### Bug Fixes

* **gates:** close the backtick and process-substitution producer-scan gaps ([#563](https://github.com/chris-yyau/busdriver/issues/563)) ([#798](https://github.com/chris-yyau/busdriver/issues/798)) ([8e37c50](https://github.com/chris-yyau/busdriver/commit/8e37c5072359117405eafee17d52b26c34753fb5)), closes [#562](https://github.com/chris-yyau/busdriver/issues/562) [#742](https://github.com/chris-yyau/busdriver/issues/742)

## [2.1.4](https://github.com/chris-yyau/busdriver/compare/v2.1.3...v2.1.4) (2026-08-30)


### Bug Fixes

* **litmus:** hash the reviewed bytes and pin all four marker sites ([#576](https://github.com/chris-yyau/busdriver/issues/576)) ([#795](https://github.com/chris-yyau/busdriver/issues/795)) ([a48ae82](https://github.com/chris-yyau/busdriver/commit/a48ae82865db40dee1832dd4c47ba7c3ab85cdc8)), closes [280/#281](https://github.com/chris-yyau/busdriver/issues/281) [#545](https://github.com/chris-yyau/busdriver/issues/545) [#252](https://github.com/chris-yyau/busdriver/issues/252) [#713](https://github.com/chris-yyau/busdriver/issues/713) [#252](https://github.com/chris-yyau/busdriver/issues/252) [#790](https://github.com/chris-yyau/busdriver/issues/790) [#325](https://github.com/chris-yyau/busdriver/issues/325) [#325](https://github.com/chris-yyau/busdriver/issues/325)

## [2.1.3](https://github.com/chris-yyau/busdriver/compare/v2.1.2...v2.1.3) (2026-08-29)


### Bug Fixes

* **litmus:** wait for review lock before refusing marker write ([#794](https://github.com/chris-yyau/busdriver/issues/794)) ([#796](https://github.com/chris-yyau/busdriver/issues/796)) ([e2b8b1d](https://github.com/chris-yyau/busdriver/commit/e2b8b1dcc439e1968f1241e7722cfb562d39a25b))

## [2.1.2](https://github.com/chris-yyau/busdriver/compare/v2.1.1...v2.1.2) (2026-08-29)


### Bug Fixes

* **litmus:** close [#790](https://github.com/chris-yyau/busdriver/issues/790) — order the delayed builtin marker write against other publishers ([#792](https://github.com/chris-yyau/busdriver/issues/792)) ([b8396f7](https://github.com/chris-yyau/busdriver/commit/b8396f7b17275c8701e27ac1fec509edd4876fc3)), closes [#576](https://github.com/chris-yyau/busdriver/issues/576) [#794](https://github.com/chris-yyau/busdriver/issues/794) [#794](https://github.com/chris-yyau/busdriver/issues/794)

## [2.1.1](https://github.com/chris-yyau/busdriver/compare/v2.1.0...v2.1.1) (2026-08-29)


### Bug Fixes

* **grok:** close [#785](https://github.com/chris-yyau/busdriver/issues/785) — refuse at preflight when the runtime socket is a symlink ([#791](https://github.com/chris-yyau/busdriver/issues/791)) ([d02da5c](https://github.com/chris-yyau/busdriver/commit/d02da5ccf8b3502eb7960d0c63d85ce2d2b8079b))

# [2.1.0](https://github.com/chris-yyau/busdriver/compare/v2.0.2...v2.1.0) (2026-08-29)


### Features

* **integrity:** pin gate-script launchers by content, not by command ([#742](https://github.com/chris-yyau/busdriver/issues/742)) ([#786](https://github.com/chris-yyau/busdriver/issues/786)) ([b623d54](https://github.com/chris-yyau/busdriver/commit/b623d5483d9513bf77a65d7ca837c7b27182c525)), closes [#737](https://github.com/chris-yyau/busdriver/issues/737) [#325](https://github.com/chris-yyau/busdriver/issues/325)

## [2.0.2](https://github.com/chris-yyau/busdriver/compare/v2.0.1...v2.0.2) (2026-08-29)


### Bug Fixes

* **hooks:** close [#777](https://github.com/chris-yyau/busdriver/issues/777) — document disableAllHooks as a platform limit, pin the tree clean ([#787](https://github.com/chris-yyau/busdriver/issues/787)) ([287e9e9](https://github.com/chris-yyau/busdriver/commit/287e9e9a1f0c9a1a7c5e52d41a5e7e9435afac9c)), closes [#784](https://github.com/chris-yyau/busdriver/issues/784)

## [2.0.1](https://github.com/chris-yyau/busdriver/compare/v2.0.0...v2.0.1) (2026-08-28)


### Bug Fixes

* **hooks:** close the outer-shell gate bypass with a fail-closed first hop ([#713](https://github.com/chris-yyau/busdriver/issues/713)) ([#778](https://github.com/chris-yyau/busdriver/issues/778)) ([47d2d37](https://github.com/chris-yyau/busdriver/commit/47d2d379894a9166b2c93c6a0957256b5cb041cd))

# [2.0.0](https://github.com/chris-yyau/busdriver/compare/v1.113.0...v2.0.0) (2026-08-26)


* refactor(skills)!: trim busdriver to the pipeline-only skill set (ADR 0048) ([#773](https://github.com/chris-yyau/busdriver/issues/773)) ([cb1fb74](https://github.com/chris-yyau/busdriver/commit/cb1fb74c21faf9bb5537aad99b08b19119fd3454))


### BREAKING CHANGES

* language pattern libraries, framework guides, third-party
toolbox skills, and the ADR 0010 vault are no longer shipped by busdriver.

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>

* chore(manifest): prune deleted skills from the upstream manifest and config (ADR 0048)

Drops .upstream-sources.json entries for every deleted skill, archive path, command
shim and agent (1343 -> 418 tracked files) and the 9 upstreams left with no files;
removes the vendored-skill exceptions from .gitignore, .gitleaks.toml and
.claude/review-exclude.

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>

* refactor(orchestrator): rewire routing, supplements, and docs (ADR 0048)

- tasks-catalog.md / domain-supplements.md rewritten to what still exists; third-party
  toolbox skills become best-effort *(personal)* routes surfaced via ~/.claude/skills
- orchestrator Phase 4/5 dispatch lists trimmed; Vault section removed; the former
  security-scan pass is kept as security-review + skill-supply-chain supplement
- supplements manifest/targets retargeted; orphaned nutrient-api-terms dropped from
  the upstream manifest (its file was deleted in the first commit)
- agents/commands/skills/tests: dangling references to deleted skills removed
- tests.yml no longer shellchecks the deleted tests/test-vault-references.sh
- imagegen Wiring paragraph no longer routes to the deleted direction skills
- CLAUDE.md SETTLED paragraph replaced with the three-source skill model; README
  language table replaced with the domain-reviewer table
- ADR 0048 added; ADR 0010 marked superseded

Co-Authored-By: Claude Fable 5 <noreply@anthropic.com>
Co-Authored-By: Claude Opus 5 (1M context) <noreply@anthropic.com>

# [1.113.0](https://github.com/chris-yyau/busdriver/compare/v1.112.8...v1.113.0) (2026-08-25)


### Features

* **pr-grind:** drop cursor (Bugbot) from ack registry again (ADR 0047) ([#770](https://github.com/chris-yyau/busdriver/issues/770)) ([0226ff4](https://github.com/chris-yyau/busdriver/commit/0226ff458b0bbd5076fb716d9a2508580b58aeb6))

## [1.112.8](https://github.com/chris-yyau/busdriver/compare/v1.112.7...v1.112.8) (2026-08-25)


### Bug Fixes

* **gate-scripts:** recognize multiarch and dash-versioned interpreters in command position ([#565](https://github.com/chris-yyau/busdriver/issues/565)) ([#766](https://github.com/chris-yyau/busdriver/issues/766)) ([b950436](https://github.com/chris-yyau/busdriver/commit/b950436ea2033bf65cf189a6f9dfdb781d50d0a1)), closes [#562](https://github.com/chris-yyau/busdriver/issues/562)

## [1.112.7](https://github.com/chris-yyau/busdriver/compare/v1.112.6...v1.112.7) (2026-08-25)


### Bug Fixes

* **pr-grind:** preflight definite write blocks before worker dispatch ([#625](https://github.com/chris-yyau/busdriver/issues/625)) ([#765](https://github.com/chris-yyau/busdriver/issues/765)) ([99c9406](https://github.com/chris-yyau/busdriver/commit/99c9406f0bc1fc47927ac88f5d06fe1036769fce))

## [1.112.6](https://github.com/chris-yyau/busdriver/compare/v1.112.5...v1.112.6) (2026-08-25)


### Bug Fixes

* **pr-grind:** pace Codex retrigger with live wait-round budget ([#679](https://github.com/chris-yyau/busdriver/issues/679)) ([#763](https://github.com/chris-yyau/busdriver/issues/763)) ([5c2b6a8](https://github.com/chris-yyau/busdriver/commit/5c2b6a8244fd8fbf1c9f7bc53bad54ab8a4f5a85))

## [1.112.5](https://github.com/chris-yyau/busdriver/compare/v1.112.4...v1.112.5) (2026-08-25)


### Bug Fixes

* **tests:** make opencode case generator status load-bearing ([#730](https://github.com/chris-yyau/busdriver/issues/730)) ([#762](https://github.com/chris-yyau/busdriver/issues/762)) ([b9953a0](https://github.com/chris-yyau/busdriver/commit/b9953a03e86470deaa68ccdc68a439ece5e54d9e))

## [1.112.4](https://github.com/chris-yyau/busdriver/compare/v1.112.3...v1.112.4) (2026-08-25)


### Bug Fixes

* **litmus:** align severity taxonomy in fallback and metrics ([#542](https://github.com/chris-yyau/busdriver/issues/542)) ([#754](https://github.com/chris-yyau/busdriver/issues/754)) ([35e8f7d](https://github.com/chris-yyau/busdriver/commit/35e8f7dd20cb9cbea463da4646496f89ee14f3b8))

## [1.112.3](https://github.com/chris-yyau/busdriver/compare/v1.112.2...v1.112.3) (2026-08-25)


### Bug Fixes

* **opencode:** wire auth-staging tests to production helper ([#618](https://github.com/chris-yyau/busdriver/issues/618)) ([#761](https://github.com/chris-yyau/busdriver/issues/761)) ([8bc8fd1](https://github.com/chris-yyau/busdriver/commit/8bc8fd151a294a322f9b490e2c59e758708b2372))

## [1.112.2](https://github.com/chris-yyau/busdriver/compare/v1.112.1...v1.112.2) (2026-08-25)


### Bug Fixes

* **careful-guard:** scan rm argv only at command-word indexes ([#745](https://github.com/chris-yyau/busdriver/issues/745)) ([#760](https://github.com/chris-yyau/busdriver/issues/760)) ([735a986](https://github.com/chris-yyau/busdriver/commit/735a986632821c941265a3c589e25bd03aa3899e))

## [1.112.1](https://github.com/chris-yyau/busdriver/compare/v1.112.0...v1.112.1) (2026-08-24)


### Bug Fixes

* **routes:** align every live Claude model route with the Opus-only work policy ([#747](https://github.com/chris-yyau/busdriver/issues/747)) ([#757](https://github.com/chris-yyau/busdriver/issues/757)) ([eaa5265](https://github.com/chris-yyau/busdriver/commit/eaa526511fac84ae89fbd02f284284d5ead3e42a))

# [1.112.0](https://github.com/chris-yyau/busdriver/compare/v1.111.0...v1.112.0) (2026-08-24)


### Features

* **hooks:** add bounded fail-open Read size advisory ([#626](https://github.com/chris-yyau/busdriver/issues/626)) ([#756](https://github.com/chris-yyau/busdriver/issues/756)) ([e88f300](https://github.com/chris-yyau/busdriver/commit/e88f3005d7dea83698a620bdfa9bf40028819f6d))

# [1.111.0](https://github.com/chris-yyau/busdriver/compare/v1.110.14...v1.111.0) (2026-08-24)


### Features

* **dispatch-cli:** land pi-read rename and delete the shipped model default ([#755](https://github.com/chris-yyau/busdriver/issues/755)) ([2ca9675](https://github.com/chris-yyau/busdriver/commit/2ca967545c90ec1c775e618c2a8e0314829ba59f))

## [1.110.14](https://github.com/chris-yyau/busdriver/compare/v1.110.13...v1.110.14) (2026-08-23)


### Bug Fixes

* **gitcmd_detect:** narrow the [#589](https://github.com/chris-yyau/busdriver/issues/589) glob rule to quoted literals ([#589](https://github.com/chris-yyau/busdriver/issues/589)) ([#749](https://github.com/chris-yyau/busdriver/issues/749)) ([419f60e](https://github.com/chris-yyau/busdriver/commit/419f60ebd63a82d6dcdf1ba253947136ddd3bb51))

## [1.110.13](https://github.com/chris-yyau/busdriver/compare/v1.110.12...v1.110.13) (2026-08-23)


### Bug Fixes

* **pr-grind:** bound HEAD_PUSH_DATE events fetch to one page ([#624](https://github.com/chris-yyau/busdriver/issues/624)) ([#743](https://github.com/chris-yyau/busdriver/issues/743)) ([9763781](https://github.com/chris-yyau/busdriver/commit/976378163d6359e429b689e87ad15e186e24b1e1)), closes [#269](https://github.com/chris-yyau/busdriver/issues/269) [#271-class](https://github.com/chris-yyau/busdriver/issues/271-class) [269/#271](https://github.com/chris-yyau/busdriver/issues/271) [#271](https://github.com/chris-yyau/busdriver/issues/271) [#271](https://github.com/chris-yyau/busdriver/issues/271) [#271](https://github.com/chris-yyau/busdriver/issues/271) [#271](https://github.com/chris-yyau/busdriver/issues/271)

## [1.110.12](https://github.com/chris-yyau/busdriver/compare/v1.110.11...v1.110.12) (2026-08-23)


### Bug Fixes

* **dispatcher:** treat zombie children as dead without group enumeration ([#582](https://github.com/chris-yyau/busdriver/issues/582)) ([#746](https://github.com/chris-yyau/busdriver/issues/746)) ([1fe6667](https://github.com/chris-yyau/busdriver/commit/1fe66675559a223eb11ebf4617d9d4729e3a3d66))

## [1.110.11](https://github.com/chris-yyau/busdriver/compare/v1.110.10...v1.110.11) (2026-08-23)


### Bug Fixes

* **lease:** return skip slots only when audit append definitely did not write ([#549](https://github.com/chris-yyau/busdriver/issues/549)) ([#744](https://github.com/chris-yyau/busdriver/issues/744)) ([af79942](https://github.com/chris-yyau/busdriver/commit/af79942e3ca71aa3c51bee6b3a929fad760558eb))

## [1.110.10](https://github.com/chris-yyau/busdriver/compare/v1.110.9...v1.110.10) (2026-08-23)


### Bug Fixes

* **careful-guard:** gate rm scan on command position, honor quote provenance ([#585](https://github.com/chris-yyau/busdriver/issues/585)) ([#741](https://github.com/chris-yyau/busdriver/issues/741)) ([aa507cd](https://github.com/chris-yyau/busdriver/commit/aa507cde4fb79079e35eee5a3fb0ecaf4f98a71a))

## [1.110.9](https://github.com/chris-yyau/busdriver/compare/v1.110.8...v1.110.9) (2026-08-23)


### Bug Fixes

* **codex-retrigger:** keep the claim while a nudge post is in flight ([#677](https://github.com/chris-yyau/busdriver/issues/677)) ([#739](https://github.com/chris-yyau/busdriver/issues/739)) ([4f526e7](https://github.com/chris-yyau/busdriver/commit/4f526e7682d07fdd0aec2deb35d7c4ffeb56ef5f))

## [1.110.8](https://github.com/chris-yyau/busdriver/compare/v1.110.7...v1.110.8) (2026-08-23)


### Bug Fixes

* **skills:** align planned pipeline with ADR 0038 test ordering ([#653](https://github.com/chris-yyau/busdriver/issues/653)) ([#736](https://github.com/chris-yyau/busdriver/issues/736)) ([f35704c](https://github.com/chris-yyau/busdriver/commit/f35704c910c66fe8688b4dd3d3207d435297bc15))

## [1.110.7](https://github.com/chris-yyau/busdriver/compare/v1.110.6...v1.110.7) (2026-08-22)


### Bug Fixes

* **blueprint-review:** salvage complete reviewer verdicts on non-zero exit ([#714](https://github.com/chris-yyau/busdriver/issues/714)) ([#738](https://github.com/chris-yyau/busdriver/issues/738)) ([af1d531](https://github.com/chris-yyau/busdriver/commit/af1d531be177f12115e43c3e4e57ac4182582e65)), closes [#616](https://github.com/chris-yyau/busdriver/issues/616) [#704](https://github.com/chris-yyau/busdriver/issues/704)

## [1.110.6](https://github.com/chris-yyau/busdriver/compare/v1.110.5...v1.110.6) (2026-08-22)


### Bug Fixes

* **gates:** bind for/select loop variables in marker_check ([#638](https://github.com/chris-yyau/busdriver/issues/638)) ([#728](https://github.com/chris-yyau/busdriver/issues/728)) ([0ba72cc](https://github.com/chris-yyau/busdriver/commit/0ba72cc131027e03aa2a9ccd2e46f6c00df8b3ff)), closes [516/#539](https://github.com/chris-yyau/busdriver/issues/539) [#643](https://github.com/chris-yyau/busdriver/issues/643)

## [1.110.5](https://github.com/chris-yyau/busdriver/compare/v1.110.4...v1.110.5) (2026-08-22)


### Bug Fixes

* **systematic-debugging:** stop mandating TDD ordering on bug-fix route ([#657](https://github.com/chris-yyau/busdriver/issues/657)) ([#732](https://github.com/chris-yyau/busdriver/issues/732)) ([04dc302](https://github.com/chris-yyau/busdriver/commit/04dc302f33511dd87a3cc8cb54c87e0672ef1ff1))

## [1.110.4](https://github.com/chris-yyau/busdriver/compare/v1.110.3...v1.110.4) (2026-08-22)


### Bug Fixes

* **dispatch-cli:** treat banner-only opencode output as an empty verdict ([#541](https://github.com/chris-yyau/busdriver/issues/541)) ([#734](https://github.com/chris-yyau/busdriver/issues/734)) ([749ada8](https://github.com/chris-yyau/busdriver/commit/749ada8b480101bc1ce8033b39750f6635bc8a87))

## [1.110.3](https://github.com/chris-yyau/busdriver/compare/v1.110.2...v1.110.3) (2026-08-22)


### Bug Fixes

* **gate:** read a glob bracket class the way the shell does ([#708](https://github.com/chris-yyau/busdriver/issues/708)) ([#723](https://github.com/chris-yyau/busdriver/issues/723)) ([002ab35](https://github.com/chris-yyau/busdriver/commit/002ab35d52279c526ef83bc36e9e31e505ded304)), closes [#519](https://github.com/chris-yyau/busdriver/issues/519) [#519](https://github.com/chris-yyau/busdriver/issues/519) [#519](https://github.com/chris-yyau/busdriver/issues/519) [#519](https://github.com/chris-yyau/busdriver/issues/519) [#725](https://github.com/chris-yyau/busdriver/issues/725) [#519](https://github.com/chris-yyau/busdriver/issues/519) [#519](https://github.com/chris-yyau/busdriver/issues/519) [#519](https://github.com/chris-yyau/busdriver/issues/519)

## [1.110.2](https://github.com/chris-yyau/busdriver/compare/v1.110.1...v1.110.2) (2026-08-22)


### Bug Fixes

* **ack-ledger:** reject non-review status descriptions in Tier E ([#721](https://github.com/chris-yyau/busdriver/issues/721)) ([dabf717](https://github.com/chris-yyau/busdriver/commit/dabf7177d6a452e103efdbff20a9496dce5576f3)), closes [#709](https://github.com/chris-yyau/busdriver/issues/709) [#353](https://github.com/chris-yyau/busdriver/issues/353) [#294](https://github.com/chris-yyau/busdriver/issues/294) [#709](https://github.com/chris-yyau/busdriver/issues/709) [#709](https://github.com/chris-yyau/busdriver/issues/709) [#709](https://github.com/chris-yyau/busdriver/issues/709) [#353](https://github.com/chris-yyau/busdriver/issues/353) [#294](https://github.com/chris-yyau/busdriver/issues/294) [#709](https://github.com/chris-yyau/busdriver/issues/709) [#664](https://github.com/chris-yyau/busdriver/issues/664)

## [1.110.1](https://github.com/chris-yyau/busdriver/compare/v1.110.0...v1.110.1) (2026-08-22)


### Bug Fixes

* **gate:** scan here-string shell payloads as programs ([#643](https://github.com/chris-yyau/busdriver/issues/643)) ([#722](https://github.com/chris-yyau/busdriver/issues/722)) ([d999c6d](https://github.com/chris-yyau/busdriver/commit/d999c6d061eecf8ad0afb18d89dcd4cfa6a2f635))

# [1.110.0](https://github.com/chris-yyau/busdriver/compare/v1.109.14...v1.110.0) (2026-08-22)


### Features

* **skills:** writing-prose skill on a write-blocked agy-prose dispatch lane ([#720](https://github.com/chris-yyau/busdriver/issues/720)) ([3ee8da4](https://github.com/chris-yyau/busdriver/commit/3ee8da43eb7260f081526410b2c9221dcfd3ec05))

## [1.109.14](https://github.com/chris-yyau/busdriver/compare/v1.109.13...v1.109.14) (2026-08-21)


### Bug Fixes

* **dispatch-cli:** run grok under a fail-closed custom sandbox profile ([#704](https://github.com/chris-yyau/busdriver/issues/704)) ([95f44dc](https://github.com/chris-yyau/busdriver/commit/95f44dc20d3f684846b01fc1285c429fb7dafcd8)), closes [#595](https://github.com/chris-yyau/busdriver/issues/595)

## [1.109.13](https://github.com/chris-yyau/busdriver/compare/v1.109.12...v1.109.13) (2026-08-21)


### Bug Fixes

* **pre-merge:** record every gate-authorized merge so absence is evidence ([#667](https://github.com/chris-yyau/busdriver/issues/667)) ([#718](https://github.com/chris-yyau/busdriver/issues/718)) ([988efd8](https://github.com/chris-yyau/busdriver/commit/988efd837941484d4671ea683f10fc67888c3a90)), closes [#519](https://github.com/chris-yyau/busdriver/issues/519)

## [1.109.12](https://github.com/chris-yyau/busdriver/compare/v1.109.11...v1.109.12) (2026-08-20)


### Bug Fixes

* **pre-merge:** name which evidence path failed on an ambiguous release ([#672](https://github.com/chris-yyau/busdriver/issues/672)) ([#717](https://github.com/chris-yyau/busdriver/issues/717)) ([8b0668d](https://github.com/chris-yyau/busdriver/commit/8b0668d0ec15177c7ccf14b7ffa7146518c55aa6)), closes [664/#709](https://github.com/chris-yyau/busdriver/issues/709)

## [1.109.11](https://github.com/chris-yyau/busdriver/compare/v1.109.10...v1.109.11) (2026-08-20)


### Bug Fixes

* **gateguard:** contain the gate and move consent out of the repository namespace ([#616](https://github.com/chris-yyau/busdriver/issues/616)) ([#715](https://github.com/chris-yyau/busdriver/issues/715)) ([db806e4](https://github.com/chris-yyau/busdriver/commit/db806e45f157d30563640a4645432a913f3336be)), closes [#629](https://github.com/chris-yyau/busdriver/issues/629) [#712](https://github.com/chris-yyau/busdriver/issues/712) [#712](https://github.com/chris-yyau/busdriver/issues/712) [#325](https://github.com/chris-yyau/busdriver/issues/325) [#712](https://github.com/chris-yyau/busdriver/issues/712) [#612](https://github.com/chris-yyau/busdriver/issues/612) [#712](https://github.com/chris-yyau/busdriver/issues/712) [660/#703](https://github.com/chris-yyau/busdriver/issues/703)

## [1.109.10](https://github.com/chris-yyau/busdriver/compare/v1.109.9...v1.109.10) (2026-08-19)


### Bug Fixes

* **pre-merge:** confirm merges against the GitHub API, not CLI chatter ([#664](https://github.com/chris-yyau/busdriver/issues/664)) ([#709](https://github.com/chris-yyau/busdriver/issues/709)) ([9b58f6b](https://github.com/chris-yyau/busdriver/commit/9b58f6b106b60a2cd0cef33c77edd163961217f5)), closes [#98](https://github.com/chris-yyau/busdriver/issues/98)

## [1.109.9](https://github.com/chris-yyau/busdriver/compare/v1.109.8...v1.109.9) (2026-08-19)


### Bug Fixes

* **gate:** ask the glob probe the shell variants and the operator splits ([#640](https://github.com/chris-yyau/busdriver/issues/640)) ([#707](https://github.com/chris-yyau/busdriver/issues/707)) ([2a5fa3c](https://github.com/chris-yyau/busdriver/commit/2a5fa3c4dbd05d474bb918a1b6f7ac5a8e3cfad4))

## [1.109.8](https://github.com/chris-yyau/busdriver/compare/v1.109.7...v1.109.8) (2026-08-19)


### Bug Fixes

* **blueprint-review:** re-derive PASS from the arbiter verdict, never inherit it ([#656](https://github.com/chris-yyau/busdriver/issues/656)) ([#702](https://github.com/chris-yyau/busdriver/issues/702)) ([3fe9b56](https://github.com/chris-yyau/busdriver/commit/3fe9b56a1834c3824a79de2c451b50bdfaaba320)), closes [#449](https://github.com/chris-yyau/busdriver/issues/449)
* **containment:** derive passwd HOME in a sterile child ([#660](https://github.com/chris-yyau/busdriver/issues/660)) ([#703](https://github.com/chris-yyau/busdriver/issues/703)) ([bca956c](https://github.com/chris-yyau/busdriver/commit/bca956cb9fa0fb59421ec8a2ffec0f3e76a554a3))

## [1.109.7](https://github.com/chris-yyau/busdriver/compare/v1.109.6...v1.109.7) (2026-08-19)


### Bug Fixes

* **pi-cert:** close [#692](https://github.com/chris-yyau/busdriver/issues/692) gaps 2/3 with per-anchor uniqueness checks ([#696](https://github.com/chris-yyau/busdriver/issues/696)) ([a3fbb99](https://github.com/chris-yyau/busdriver/commit/a3fbb995ada684e6de2b8c66a7129538e2ec17ae))

## [1.109.6](https://github.com/chris-yyau/busdriver/compare/v1.109.5...v1.109.6) (2026-08-19)


### Bug Fixes

* **design-gate:** let a docs-only commit past the design review ([#685](https://github.com/chris-yyau/busdriver/issues/685)) ([#697](https://github.com/chris-yyau/busdriver/issues/697)) ([1e1069f](https://github.com/chris-yyau/busdriver/commit/1e1069f222f52fcf96f4c24b3537c760cad540dd))

## [1.109.5](https://github.com/chris-yyau/busdriver/compare/v1.109.4...v1.109.5) (2026-08-18)


### Bug Fixes

* **gate:** name the silent skip-lease refusals in the block message ([#681](https://github.com/chris-yyau/busdriver/issues/681)) ([#699](https://github.com/chris-yyau/busdriver/issues/699)) ([3ea037f](https://github.com/chris-yyau/busdriver/commit/3ea037f54214d57d97716089e64202fdb345960a))

## [1.109.4](https://github.com/chris-yyau/busdriver/compare/v1.109.3...v1.109.4) (2026-08-18)


### Bug Fixes

* **pr-grind:** report the real commit SHA when a re-invoked fix-round has landed ([#698](https://github.com/chris-yyau/busdriver/issues/698)) ([15c7d31](https://github.com/chris-yyau/busdriver/commit/15c7d31b44372f5f82376dd4cac47fed749739fd)), closes [#668](https://github.com/chris-yyau/busdriver/issues/668)

## [1.109.3](https://github.com/chris-yyau/busdriver/compare/v1.109.2...v1.109.3) (2026-08-18)


### Bug Fixes

* **dispatch:** scope every agy dispatch to the CWD via --add-dir ([#695](https://github.com/chris-yyau/busdriver/issues/695)) ([fb4c816](https://github.com/chris-yyau/busdriver/commit/fb4c816477d4472a2fbf4d1bf28fb9acbb8c5eb9)), closes [#686](https://github.com/chris-yyau/busdriver/issues/686)

## [1.109.2](https://github.com/chris-yyau/busdriver/compare/v1.109.1...v1.109.2) (2026-08-18)


### Bug Fixes

* **ack-ledger:** read Codex's comment-form verdicts ([#690](https://github.com/chris-yyau/busdriver/issues/690)) ([#693](https://github.com/chris-yyau/busdriver/issues/693)) ([b6e3585](https://github.com/chris-yyau/busdriver/commit/b6e3585bc0ea960d6973cd3a526917f2dca2c1fb)), closes [#687](https://github.com/chris-yyau/busdriver/issues/687) [#688](https://github.com/chris-yyau/busdriver/issues/688) [#687](https://github.com/chris-yyau/busdriver/issues/687) [#687](https://github.com/chris-yyau/busdriver/issues/687) [#688](https://github.com/chris-yyau/busdriver/issues/688) [#694](https://github.com/chris-yyau/busdriver/issues/694) [#691](https://github.com/chris-yyau/busdriver/issues/691)

## [1.109.1](https://github.com/chris-yyau/busdriver/compare/v1.109.0...v1.109.1) (2026-08-18)


### Bug Fixes

* **dispatch-cli:** certify pi 0.84.2 and pin the certification ritual with tests ([#694](https://github.com/chris-yyau/busdriver/issues/694)) ([3338ea5](https://github.com/chris-yyau/busdriver/commit/3338ea514b5f9803c276eb3c74de3c46dba21537))

# [1.109.0](https://github.com/chris-yyau/busdriver/compare/v1.108.0...v1.109.0) (2026-08-17)


### Features

* **pr-grind:** re-add cursor (Bugbot) to the ack registry (ADR 0041) ([#691](https://github.com/chris-yyau/busdriver/issues/691)) ([830d68e](https://github.com/chris-yyau/busdriver/commit/830d68eb9050542ca08a40b1121f664a3da208f2))

# [1.108.0](https://github.com/chris-yyau/busdriver/compare/v1.107.4...v1.108.0) (2026-08-17)


### Features

* **dispatch-cli:** route repo reads to a new agy-read lane ([#687](https://github.com/chris-yyau/busdriver/issues/687)) ([c409d76](https://github.com/chris-yyau/busdriver/commit/c409d76714cb05c512cc57d8e668fb0c7ea5bc36)), closes [#689](https://github.com/chris-yyau/busdriver/issues/689)

## [1.107.4](https://github.com/chris-yyau/busdriver/compare/v1.107.3...v1.107.4) (2026-08-17)


### Bug Fixes

* **pr-grind:** make the ADR 0012 head_sha join reachable across sha forms ([#682](https://github.com/chris-yyau/busdriver/issues/682)) ([#684](https://github.com/chris-yyau/busdriver/issues/684)) ([3dee6d0](https://github.com/chris-yyau/busdriver/commit/3dee6d05842b45228b5715c58f0957dc43e867c9)), closes [#302](https://github.com/chris-yyau/busdriver/issues/302)

## [1.107.3](https://github.com/chris-yyau/busdriver/compare/v1.107.2...v1.107.3) (2026-08-15)


### Bug Fixes

* **pr-grind:** gate the worker Codex nudge on the staged index ([#678](https://github.com/chris-yyau/busdriver/issues/678)) ([#680](https://github.com/chris-yyau/busdriver/issues/680)) ([6167f9e](https://github.com/chris-yyau/busdriver/commit/6167f9e5885759ed452c8546c3602990e1f746f8)), closes [#673](https://github.com/chris-yyau/busdriver/issues/673)

## [1.107.2](https://github.com/chris-yyau/busdriver/compare/v1.107.1...v1.107.2) (2026-08-15)


### Bug Fixes

* **pr-grind:** make the Codex re-trigger bounded-N instead of one-shot ([#673](https://github.com/chris-yyau/busdriver/issues/673)) ([#676](https://github.com/chris-yyau/busdriver/issues/676)) ([3f7d1cf](https://github.com/chris-yyau/busdriver/commit/3f7d1cf64f69a89ad6e04ecd841d5d5603f5494a)), closes [#670](https://github.com/chris-yyau/busdriver/issues/670)

## [1.107.1](https://github.com/chris-yyau/busdriver/compare/v1.107.0...v1.107.1) (2026-08-14)


### Bug Fixes

* **design-marker:** make listing truncation knowable, doc keys canonical ([#671](https://github.com/chris-yyau/busdriver/issues/671)) ([#674](https://github.com/chris-yyau/busdriver/issues/674)) ([89bbf71](https://github.com/chris-yyau/busdriver/commit/89bbf71f3e29b07cba05ecb9f4def3b93dead737)), closes [#670](https://github.com/chris-yyau/busdriver/issues/670) [#670](https://github.com/chris-yyau/busdriver/issues/670) [#670](https://github.com/chris-yyau/busdriver/issues/670)

# [1.107.0](https://github.com/chris-yyau/busdriver/compare/v1.106.9...v1.107.0) (2026-08-14)


### Features

* **design-clear:** add --all-for-doc bulk release ([#665](https://github.com/chris-yyau/busdriver/issues/665)) ([#670](https://github.com/chris-yyau/busdriver/issues/670)) ([56cd952](https://github.com/chris-yyau/busdriver/commit/56cd9529eb35bb33e595bd069de02bfd28e90ba0)), closes [#405](https://github.com/chris-yyau/busdriver/issues/405) [#519](https://github.com/chris-yyau/busdriver/issues/519)

## [1.106.9](https://github.com/chris-yyau/busdriver/compare/v1.106.8...v1.106.9) (2026-08-14)


### Bug Fixes

* **dispatch:** ship no auditor model default; add zenmux capability skill ([#666](https://github.com/chris-yyau/busdriver/issues/666)) ([45bde9c](https://github.com/chris-yyau/busdriver/commit/45bde9c000a8ee818f66f00855d3f6b5fd2c2d71)), closes [#594](https://github.com/chris-yyau/busdriver/issues/594)

## [1.106.8](https://github.com/chris-yyau/busdriver/compare/v1.106.7...v1.106.8) (2026-08-13)


### Bug Fixes

* **blueprint-review:** trajectory auto-stop must park, never approve ([#656](https://github.com/chris-yyau/busdriver/issues/656)) ([#663](https://github.com/chris-yyau/busdriver/issues/663)) ([6f3f71e](https://github.com/chris-yyau/busdriver/commit/6f3f71e261982ec1ec9958523c73d27fd4806bba)), closes [#355](https://github.com/chris-yyau/busdriver/issues/355) [#355](https://github.com/chris-yyau/busdriver/issues/355)

## [1.106.7](https://github.com/chris-yyau/busdriver/compare/v1.106.6...v1.106.7) (2026-08-13)


### Bug Fixes

* **orchestrator:** stop mandating TDD ordering as a Phase 4 default ([#652](https://github.com/chris-yyau/busdriver/issues/652)) ([9ad8dd9](https://github.com/chris-yyau/busdriver/commit/9ad8dd913ba042326f2472a98aa6ed254da5a16c))

## [1.106.6](https://github.com/chris-yyau/busdriver/compare/v1.106.5...v1.106.6) (2026-08-13)


### Bug Fixes

* **gate:** walk past an operand-taking wrapper to reach git/gh ([#641](https://github.com/chris-yyau/busdriver/issues/641)) ([#650](https://github.com/chris-yyau/busdriver/issues/650)) ([113811d](https://github.com/chris-yyau/busdriver/commit/113811db21ba3e3ee2ed57f5f707be642f8349f5)), closes [587/#593](https://github.com/chris-yyau/busdriver/issues/593) [#593](https://github.com/chris-yyau/busdriver/issues/593) [#593](https://github.com/chris-yyau/busdriver/issues/593) [#639](https://github.com/chris-yyau/busdriver/issues/639) [#654](https://github.com/chris-yyau/busdriver/issues/654)

## [1.106.5](https://github.com/chris-yyau/busdriver/compare/v1.106.4...v1.106.5) (2026-08-12)


### Bug Fixes

* **ci:** stop surface (c) certifying what it never checked, add (f) liveness ([#648](https://github.com/chris-yyau/busdriver/issues/648)) ([#649](https://github.com/chris-yyau/busdriver/issues/649)) ([81b11c7](https://github.com/chris-yyau/busdriver/commit/81b11c74be18fe891aaf2f29a6393af95f2084f8)), closes [#631](https://github.com/chris-yyau/busdriver/issues/631) [#631](https://github.com/chris-yyau/busdriver/issues/631) [#631](https://github.com/chris-yyau/busdriver/issues/631) [#515](https://github.com/chris-yyau/busdriver/issues/515) [#631](https://github.com/chris-yyau/busdriver/issues/631) [#631](https://github.com/chris-yyau/busdriver/issues/631)

## [1.106.4](https://github.com/chris-yyau/busdriver/compare/v1.106.3...v1.106.4) (2026-08-12)


### Bug Fixes

* **ci:** restore the GitGuardian required check — the app was never dead ([#631](https://github.com/chris-yyau/busdriver/issues/631)) ([#646](https://github.com/chris-yyau/busdriver/issues/646)) ([48d55d3](https://github.com/chris-yyau/busdriver/commit/48d55d37815f4fb5a09dce7868e71b96eb7495f7)), closes [#630](https://github.com/chris-yyau/busdriver/issues/630) [#630](https://github.com/chris-yyau/busdriver/issues/630) [#607](https://github.com/chris-yyau/busdriver/issues/607) [#609](https://github.com/chris-yyau/busdriver/issues/609) [#610](https://github.com/chris-yyau/busdriver/issues/610) [#613](https://github.com/chris-yyau/busdriver/issues/613) [#614](https://github.com/chris-yyau/busdriver/issues/614) [#617](https://github.com/chris-yyau/busdriver/issues/617) [#619](https://github.com/chris-yyau/busdriver/issues/619) [#620](https://github.com/chris-yyau/busdriver/issues/620) [#621](https://github.com/chris-yyau/busdriver/issues/621) [#628](https://github.com/chris-yyau/busdriver/issues/628) [#630](https://github.com/chris-yyau/busdriver/issues/630) [#633](https://github.com/chris-yyau/busdriver/issues/633) [#636](https://github.com/chris-yyau/busdriver/issues/636) [#634](https://github.com/chris-yyau/busdriver/issues/634)

## [1.106.3](https://github.com/chris-yyau/busdriver/compare/v1.106.2...v1.106.3) (2026-08-12)


### Bug Fixes

* **gate:** a bare wildcard is not evidence that a helper was invoked ([#573](https://github.com/chris-yyau/busdriver/issues/573)) ([#642](https://github.com/chris-yyau/busdriver/issues/642)) ([cad36be](https://github.com/chris-yyau/busdriver/commit/cad36be9ff02c09cbdcb9f3801a916d896dace0c)), closes [#639](https://github.com/chris-yyau/busdriver/issues/639) [#640](https://github.com/chris-yyau/busdriver/issues/640)

## [1.106.2](https://github.com/chris-yyau/busdriver/compare/v1.106.1...v1.106.2) (2026-08-12)


### Bug Fixes

* **gates:** recover git commit/gh pr hidden by a torn assignment ([#593](https://github.com/chris-yyau/busdriver/issues/593)) ([#634](https://github.com/chris-yyau/busdriver/issues/634)) ([7f5313d](https://github.com/chris-yyau/busdriver/commit/7f5313d22f60e76e0cdfd88a3c0d5cd4299cb57e)), closes [#587](https://github.com/chris-yyau/busdriver/issues/587) [#587](https://github.com/chris-yyau/busdriver/issues/587) [#515](https://github.com/chris-yyau/busdriver/issues/515) [#587](https://github.com/chris-yyau/busdriver/issues/587)

## [1.106.1](https://github.com/chris-yyau/busdriver/compare/v1.106.0...v1.106.1) (2026-08-11)


### Bug Fixes

* **gateguard:** make the MultiEdit and subagent fact-force gates able to fire ([#615](https://github.com/chris-yyau/busdriver/issues/615), [#611](https://github.com/chris-yyau/busdriver/issues/611)) ([#630](https://github.com/chris-yyau/busdriver/issues/630)) ([39e6847](https://github.com/chris-yyau/busdriver/commit/39e68479cc0f01bce1665f78bded6dd278c00147)), closes [#631](https://github.com/chris-yyau/busdriver/issues/631) [#631](https://github.com/chris-yyau/busdriver/issues/631)
* **hooks:** honor --fail-closed when stdin exceeds MAX_STDIN ([#612](https://github.com/chris-yyau/busdriver/issues/612)) ([#633](https://github.com/chris-yyau/busdriver/issues/633)) ([e54425d](https://github.com/chris-yyau/busdriver/commit/e54425d1911def77f8c71ed2b346ef6ed7c8f98e)), closes [#635](https://github.com/chris-yyau/busdriver/issues/635)

# [1.106.0](https://github.com/chris-yyau/busdriver/compare/v1.105.3...v1.106.0) (2026-08-11)


### Features

* **pr-grind:** durable grind provenance so [#620](https://github.com/chris-yyau/busdriver/issues/620)'s gate fires across invocations ([#628](https://github.com/chris-yyau/busdriver/issues/628)) ([8209074](https://github.com/chris-yyau/busdriver/commit/8209074c55034ac123da25f13ae9a8510a514dc5)), closes [#325](https://github.com/chris-yyau/busdriver/issues/325)

## [1.105.3](https://github.com/chris-yyau/busdriver/compare/v1.105.2...v1.105.3) (2026-08-11)


### Bug Fixes

* **pr-grinder:** drop the worker's wholesale SKILL.md read, ordered on a false claim ([#621](https://github.com/chris-yyau/busdriver/issues/621)) ([4787cd3](https://github.com/chris-yyau/busdriver/commit/4787cd31084ce29b8f79d604dfc1f27d5ec71b56)), closes [#619](https://github.com/chris-yyau/busdriver/issues/619)

## [1.105.2](https://github.com/chris-yyau/busdriver/compare/v1.105.1...v1.105.2) (2026-08-10)


### Bug Fixes

* **pr-grind:** pin post-wait ledger guard to the CODEX_REGRACE discriminator ([#606](https://github.com/chris-yyau/busdriver/issues/606)) ([#609](https://github.com/chris-yyau/busdriver/issues/609)) ([4b35cfc](https://github.com/chris-yyau/busdriver/commit/4b35cfc847288c47096bd0d401eee98ab45baca3))

## [1.105.1](https://github.com/chris-yyau/busdriver/compare/v1.105.0...v1.105.1) (2026-08-10)


### Bug Fixes

* **dispatch-cli:** harden the opencode review lane (validated sandbox home + git-bounded cwd) ([#617](https://github.com/chris-yyau/busdriver/issues/617)) ([924cbde](https://github.com/chris-yyau/busdriver/commit/924cbdea94f2075a6bf471aceb7ea4e415f7b61c))

# [1.105.0](https://github.com/chris-yyau/busdriver/compare/v1.104.1...v1.105.0) (2026-08-10)


### Features

* **gateguard:** register fact-force hooks under strict profile ([#613](https://github.com/chris-yyau/busdriver/issues/613)) ([11b4839](https://github.com/chris-yyau/busdriver/commit/11b48397e0b540249287426e79058ce27b76c442)), closes [#611](https://github.com/chris-yyau/busdriver/issues/611)

## [1.104.1](https://github.com/chris-yyau/busdriver/compare/v1.104.0...v1.104.1) (2026-08-10)


### Bug Fixes

* **imagegen:** ask operators to accept codex's unconfined sandbox, not certify it ([#614](https://github.com/chris-yyau/busdriver/issues/614)) ([38c2270](https://github.com/chris-yyau/busdriver/commit/38c227081a3d9b25902f75ed0f498585b7778cf6))

# [1.104.0](https://github.com/chris-yyau/busdriver/compare/v1.103.0...v1.104.0) (2026-08-09)


### Features

* **imagegen:** image-generation router over codex, agy, and grok ([#608](https://github.com/chris-yyau/busdriver/issues/608)) ([a2cb534](https://github.com/chris-yyau/busdriver/commit/a2cb5346ab0c21ef122e7d41292831df2214fc39))

# [1.103.0](https://github.com/chris-yyau/busdriver/compare/v1.102.4...v1.103.0) (2026-08-09)


### Features

* **pr-grind:** drop bugbot (cursor) and devin from ack registry ([#604](https://github.com/chris-yyau/busdriver/issues/604)) ([ce1319f](https://github.com/chris-yyau/busdriver/commit/ce1319f26e31c3c344260c02426dcf6e994bd3c0))

## [1.102.4](https://github.com/chris-yyau/busdriver/compare/v1.102.3...v1.102.4) (2026-08-09)


### Bug Fixes

* **dispatch-cli:** preserve failed droid rescue output before unlink ([#597](https://github.com/chris-yyau/busdriver/issues/597)) ([#602](https://github.com/chris-yyau/busdriver/issues/602)) ([3e74109](https://github.com/chris-yyau/busdriver/commit/3e74109004ae31ccd2d10c5393622f661bf48582))

## [1.102.3](https://github.com/chris-yyau/busdriver/compare/v1.102.2...v1.102.3) (2026-08-09)


### Bug Fixes

* **dispatch-cli:** raise default timeout to 600s and archive failed-run output ([#598](https://github.com/chris-yyau/busdriver/issues/598)) ([7cb081c](https://github.com/chris-yyau/busdriver/commit/7cb081c24696bb8c49fbc42f0433b9c90cbd83a7))

## [1.102.2](https://github.com/chris-yyau/busdriver/compare/v1.102.1...v1.102.2) (2026-08-09)


### Bug Fixes

* **dispatch-cli:** refuse pre-4 bash loudly instead of silent exit-0 ([#595](https://github.com/chris-yyau/busdriver/issues/595)) ([#600](https://github.com/chris-yyau/busdriver/issues/600)) ([3b019ff](https://github.com/chris-yyau/busdriver/commit/3b019ff873f63ebb84d1aa8938a1ea7e9ab2ffeb))

## [1.102.1](https://github.com/chris-yyau/busdriver/compare/v1.102.0...v1.102.1) (2026-08-09)


### Bug Fixes

* **dispatch-cli:** add skipped status so one ineligible voice can't fail a batch ([#596](https://github.com/chris-yyau/busdriver/issues/596)) ([e78e119](https://github.com/chris-yyau/busdriver/commit/e78e119543bd240f444ef5812733653f6caf8eba)), closes [#594](https://github.com/chris-yyau/busdriver/issues/594)

# [1.102.0](https://github.com/chris-yyau/busdriver/compare/v1.101.5...v1.102.0) (2026-08-09)


### Features

* **dispatch-cli:** add pi in-tree read lane with configurable model ([#591](https://github.com/chris-yyau/busdriver/issues/591)) ([028fc8d](https://github.com/chris-yyau/busdriver/commit/028fc8d49f45c51c725af7f7e26dc2024cf00e86))

## [1.101.5](https://github.com/chris-yyau/busdriver/compare/v1.101.4...v1.101.5) (2026-08-09)


### Bug Fixes

* **gitcmd-detect:** extract payloads hidden by torn assignment values ([#587](https://github.com/chris-yyau/busdriver/issues/587)) ([30f056c](https://github.com/chris-yyau/busdriver/commit/30f056cd6a84744851e35d14db7657e24e924d15)), closes [#584](https://github.com/chris-yyau/busdriver/issues/584) [#584](https://github.com/chris-yyau/busdriver/issues/584)

## [1.101.4](https://github.com/chris-yyau/busdriver/compare/v1.101.3...v1.101.4) (2026-08-08)


### Bug Fixes

* **careful-guard:** stop warning on three shapes that were never destructive ([#555](https://github.com/chris-yyau/busdriver/issues/555)) ([7757807](https://github.com/chris-yyau/busdriver/commit/77578074c1f7fc9c295e54f4e44cae3ecc1beff5)), closes [#519](https://github.com/chris-yyau/busdriver/issues/519) [#585](https://github.com/chris-yyau/busdriver/issues/585)

## [1.101.3](https://github.com/chris-yyau/busdriver/compare/v1.101.2...v1.101.3) (2026-08-06)


### Bug Fixes

* **litmus:** serialize state writers and record run-end status ([#569](https://github.com/chris-yyau/busdriver/issues/569)) ([#581](https://github.com/chris-yyau/busdriver/issues/581)) ([bf87b5b](https://github.com/chris-yyau/busdriver/commit/bf87b5b3f284e56e65549e2fc1ab111bce41d81e))

## [1.101.2](https://github.com/chris-yyau/busdriver/compare/v1.101.1...v1.101.2) (2026-08-05)


### Bug Fixes

* **gate:** bind the pre-commit review marker to the diff it approved ([#545](https://github.com/chris-yyau/busdriver/issues/545)) ([#577](https://github.com/chris-yyau/busdriver/issues/577)) ([f1d649c](https://github.com/chris-yyau/busdriver/commit/f1d649c67c7c14cbd216521750fbb285138dbf60)), closes [#252](https://github.com/chris-yyau/busdriver/issues/252) [#576](https://github.com/chris-yyau/busdriver/issues/576)

## [1.101.1](https://github.com/chris-yyau/busdriver/compare/v1.101.0...v1.101.1) (2026-08-05)


### Bug Fixes

* **blueprint-review:** skip codex command echoes when locating the verdict ([#554](https://github.com/chris-yyau/busdriver/issues/554)) ([#571](https://github.com/chris-yyau/busdriver/issues/571)) ([98c5f80](https://github.com/chris-yyau/busdriver/commit/98c5f80af0a282404298b9175c80c25857f84455)), closes [#524](https://github.com/chris-yyau/busdriver/issues/524) [#503](https://github.com/chris-yyau/busdriver/issues/503) [#561](https://github.com/chris-yyau/busdriver/issues/561) [#551](https://github.com/chris-yyau/busdriver/issues/551) [#527](https://github.com/chris-yyau/busdriver/issues/527)

# [1.101.0](https://github.com/chris-yyau/busdriver/compare/v1.100.15...v1.101.0) (2026-08-05)


### Features

* **auditor:** read the Mechanism Witness model from config, not source ([#567](https://github.com/chris-yyau/busdriver/issues/567)) ([ad8a997](https://github.com/chris-yyau/busdriver/commit/ad8a99775f3468f56d9bc9beac30fc01f4ac03e5)), closes [#325](https://github.com/chris-yyau/busdriver/issues/325) [#325](https://github.com/chris-yyau/busdriver/issues/325) [#325](https://github.com/chris-yyau/busdriver/issues/325) [#325](https://github.com/chris-yyau/busdriver/issues/325) [#variant](https://github.com/chris-yyau/busdriver/issues/variant)

## [1.100.15](https://github.com/chris-yyau/busdriver/compare/v1.100.14...v1.100.15) (2026-08-04)


### Bug Fixes

* **gate:** scan the producer when a pipeline stage might be a shell ([#557](https://github.com/chris-yyau/busdriver/issues/557)) ([#562](https://github.com/chris-yyau/busdriver/issues/562)) ([c34e500](https://github.com/chris-yyau/busdriver/commit/c34e500595c5e20e206deb9c6933b84f8233378f)), closes [pre-#519](https://github.com/pre-/issues/519) [pre-#519](https://github.com/pre-/issues/519) [#519](https://github.com/chris-yyau/busdriver/issues/519) [pre-#519](https://github.com/pre-/issues/519) [pre-#519](https://github.com/pre-/issues/519) [#519](https://github.com/chris-yyau/busdriver/issues/519) [#565](https://github.com/chris-yyau/busdriver/issues/565)

## [1.100.14](https://github.com/chris-yyau/busdriver/compare/v1.100.13...v1.100.14) (2026-08-02)


### Bug Fixes

* **blueprint-review:** raise k3 witness budget clamp 600s to 1800s ([#559](https://github.com/chris-yyau/busdriver/issues/559)) ([c01726b](https://github.com/chris-yyau/busdriver/commit/c01726b2c73c6eff162a1133da31496d164b2fb6)), closes [#325](https://github.com/chris-yyau/busdriver/issues/325) [#547](https://github.com/chris-yyau/busdriver/issues/547) [#547](https://github.com/chris-yyau/busdriver/issues/547) [#506](https://github.com/chris-yyau/busdriver/issues/506) [#547](https://github.com/chris-yyau/busdriver/issues/547) [#506](https://github.com/chris-yyau/busdriver/issues/506)

## [1.100.13](https://github.com/chris-yyau/busdriver/compare/v1.100.12...v1.100.13) (2026-08-02)


### Bug Fixes

* **gate:** lease the design-review skip, classify file-mods by token ([#519](https://github.com/chris-yyau/busdriver/issues/519)) ([#548](https://github.com/chris-yyau/busdriver/issues/548)) ([fbb64bb](https://github.com/chris-yyau/busdriver/commit/fbb64bb52fe89f6a66773b0e59c0d984084f6b9c)), closes [#325](https://github.com/chris-yyau/busdriver/issues/325) [#325](https://github.com/chris-yyau/busdriver/issues/325)

## [1.100.12](https://github.com/chris-yyau/busdriver/compare/v1.100.11...v1.100.12) (2026-08-01)


### Bug Fixes

* **litmus:** refuse a verdict when the review is unreadable ([#546](https://github.com/chris-yyau/busdriver/issues/546)) ([cee3c7e](https://github.com/chris-yyau/busdriver/commit/cee3c7eb9807c6dbb916932d1638ef7d4aa450af)), closes [hi#severity](https://github.com/hi/issues/severity)

## [1.100.11](https://github.com/chris-yyau/busdriver/compare/v1.100.10...v1.100.11) (2026-07-31)


### Bug Fixes

* **careful-guard:** stand down in auto mode, keep SQL live everywhere ([#543](https://github.com/chris-yyau/busdriver/issues/543)) ([f847be8](https://github.com/chris-yyau/busdriver/commit/f847be806b5d906ae5f0aff093ce4a4765eb99fa))

## [1.100.10](https://github.com/chris-yyau/busdriver/compare/v1.100.9...v1.100.10) (2026-07-28)


### Bug Fixes

* **ci:** close the required-checks.lock drift fail-open ([#530](https://github.com/chris-yyau/busdriver/issues/530)) ([#534](https://github.com/chris-yyau/busdriver/issues/534)) ([a95f6d5](https://github.com/chris-yyau/busdriver/commit/a95f6d597e2d10250b34a1f4537cb7f6984788d4))

## [1.100.9](https://github.com/chris-yyau/busdriver/compare/v1.100.8...v1.100.9) (2026-07-28)


### Bug Fixes

* **blueprint-review:** stop deriving echo confinement from exc.pos ([#529](https://github.com/chris-yyau/busdriver/issues/529), [#518](https://github.com/chris-yyau/busdriver/issues/518)) ([#532](https://github.com/chris-yyau/busdriver/issues/532)) ([771f9e2](https://github.com/chris-yyau/busdriver/commit/771f9e2b5f50aa0992274a07b0acc2034ba1f0b9)), closes [#524](https://github.com/chris-yyau/busdriver/issues/524) [#503](https://github.com/chris-yyau/busdriver/issues/503)

## [1.100.8](https://github.com/chris-yyau/busdriver/compare/v1.100.7...v1.100.8) (2026-07-28)


### Bug Fixes

* **blueprint-review:** anchor the k3 reap budget at dispatch, not at the reviewer wait ([#506](https://github.com/chris-yyau/busdriver/issues/506)) ([#531](https://github.com/chris-yyau/busdriver/issues/531)) ([7ddd4bf](https://github.com/chris-yyau/busdriver/commit/7ddd4bfa7ad86d452532c5fa13c8529a0c0c7397)), closes [#325](https://github.com/chris-yyau/busdriver/issues/325) [#499](https://github.com/chris-yyau/busdriver/issues/499)

## [1.100.7](https://github.com/chris-yyau/busdriver/compare/v1.100.6...v1.100.7) (2026-07-28)


### Bug Fixes

* **blueprint-review:** don't let a log-echoed verdict preview outrank the real verdict ([#524](https://github.com/chris-yyau/busdriver/issues/524)) ([#525](https://github.com/chris-yyau/busdriver/issues/525)) ([514ad40](https://github.com/chris-yyau/busdriver/commit/514ad409753e3e2b7234191a26e032b24a168ec9)), closes [#517](https://github.com/chris-yyau/busdriver/issues/517) [#503](https://github.com/chris-yyau/busdriver/issues/503) [#503](https://github.com/chris-yyau/busdriver/issues/503) [#503](https://github.com/chris-yyau/busdriver/issues/503) [#503](https://github.com/chris-yyau/busdriver/issues/503) [#503](https://github.com/chris-yyau/busdriver/issues/503) [#503](https://github.com/chris-yyau/busdriver/issues/503) [#503](https://github.com/chris-yyau/busdriver/issues/503) [#503](https://github.com/chris-yyau/busdriver/issues/503) [#503](https://github.com/chris-yyau/busdriver/issues/503)

## [1.100.6](https://github.com/chris-yyau/busdriver/compare/v1.100.5...v1.100.6) (2026-07-28)


### Bug Fixes

* **pr-grind:** count non-reporting required checks as pending ([#515](https://github.com/chris-yyau/busdriver/issues/515)) ([#522](https://github.com/chris-yyau/busdriver/issues/522)) ([a11a5be](https://github.com/chris-yyau/busdriver/commit/a11a5be8c6a468b08ce1bd29036930c1e12176fa)), closes [#511](https://github.com/chris-yyau/busdriver/issues/511) [#failure](https://github.com/chris-yyau/busdriver/issues/failure)

## [1.100.5](https://github.com/chris-yyau/busdriver/compare/v1.100.4...v1.100.5) (2026-07-28)


### Bug Fixes

* **litmus:** give the raw-lines ceiling an env override ([#514](https://github.com/chris-yyau/busdriver/issues/514)) ([#523](https://github.com/chris-yyau/busdriver/issues/523)) ([02608be](https://github.com/chris-yyau/busdriver/commit/02608bebd336b1de89dc1896a8ca5c9b113ae1cc)), closes [#511](https://github.com/chris-yyau/busdriver/issues/511)

## [1.100.4](https://github.com/chris-yyau/busdriver/compare/v1.100.3...v1.100.4) (2026-07-28)


### Bug Fixes

* **blueprint-review:** extract the last top-level reviewer verdict ([#503](https://github.com/chris-yyau/busdriver/issues/503)) ([#517](https://github.com/chris-yyau/busdriver/issues/517)) ([4901db4](https://github.com/chris-yyau/busdriver/commit/4901db4d52724b6addfa57192d5b42332c53c235)), closes [#355](https://github.com/chris-yyau/busdriver/issues/355)

## [1.100.3](https://github.com/chris-yyau/busdriver/compare/v1.100.2...v1.100.3) (2026-07-28)


### Bug Fixes

* **hooks:** match the Opus family for the 1M window, not a pinned id ([#512](https://github.com/chris-yyau/busdriver/issues/512)) ([e2a2c16](https://github.com/chris-yyau/busdriver/commit/e2a2c16f346cdb1cda6bc380f019b7785500d1e5))

## [1.100.2](https://github.com/chris-yyau/busdriver/compare/v1.100.1...v1.100.2) (2026-07-28)


### Bug Fixes

* **pre-merge-gate:** bind pr-grind-clean marker to the reviewed commit ([#505](https://github.com/chris-yyau/busdriver/issues/505)) ([#511](https://github.com/chris-yyau/busdriver/issues/511)) ([7f1c26f](https://github.com/chris-yyau/busdriver/commit/7f1c26fcf0f78eb8b6f1fa5cf90f36c1add5b4f8))

## [1.100.1](https://github.com/chris-yyau/busdriver/compare/v1.100.0...v1.100.1) (2026-07-27)


### Bug Fixes

* **gates:** close eight cross-repo fail-opens in the marker-scoped gates ([#509](https://github.com/chris-yyau/busdriver/issues/509)) ([47bdb63](https://github.com/chris-yyau/busdriver/commit/47bdb6341548a42ea11e4806e3362c6ea7d3cccc))

# [1.100.0](https://github.com/chris-yyau/busdriver/compare/v1.99.4...v1.100.0) (2026-07-27)


### Features

* **blueprint-review:** add UltraOracle operator status line ([#502](https://github.com/chris-yyau/busdriver/issues/502)) ([#507](https://github.com/chris-yyau/busdriver/issues/507)) ([8dbec89](https://github.com/chris-yyau/busdriver/commit/8dbec895fcc4d7c9037bbfa20ebb52d0555b19ab))

## [1.99.4](https://github.com/chris-yyau/busdriver/compare/v1.99.3...v1.99.4) (2026-07-27)


### Bug Fixes

* **ultra-oracle:** make --mode background actually non-blocking ([#501](https://github.com/chris-yyau/busdriver/issues/501)) ([#504](https://github.com/chris-yyau/busdriver/issues/504)) ([a3a5108](https://github.com/chris-yyau/busdriver/commit/a3a5108d92b27731f98929280502e65eb2e8499a)), closes [#325](https://github.com/chris-yyau/busdriver/issues/325) [#499](https://github.com/chris-yyau/busdriver/issues/499) [#499](https://github.com/chris-yyau/busdriver/issues/499) [#502](https://github.com/chris-yyau/busdriver/issues/502)

## [1.99.3](https://github.com/chris-yyau/busdriver/compare/v1.99.2...v1.99.3) (2026-07-26)


### Bug Fixes

* drop stale model pins, replace codex effort ladder with an explicit tier, bound retry budgets ([#500](https://github.com/chris-yyau/busdriver/issues/500)) ([9321020](https://github.com/chris-yyau/busdriver/commit/932102011382ae32f3395d55737b0e156aefa86f)), closes [#331](https://github.com/chris-yyau/busdriver/issues/331) [#331](https://github.com/chris-yyau/busdriver/issues/331) [#325](https://github.com/chris-yyau/busdriver/issues/325)

## [1.99.2](https://github.com/chris-yyau/busdriver/compare/v1.99.1...v1.99.2) (2026-07-25)


### Bug Fixes

* **ack-ledger:** match Devin's real clean template so Case 4 stops being inert ([#496](https://github.com/chris-yyau/busdriver/issues/496)) ([#498](https://github.com/chris-yyau/busdriver/issues/498)) ([b68218a](https://github.com/chris-yyau/busdriver/commit/b68218abc30d7bfa33b4b98cd16d019fcecb7968)), closes [#489](https://github.com/chris-yyau/busdriver/issues/489) [#282](https://github.com/chris-yyau/busdriver/issues/282) [#489](https://github.com/chris-yyau/busdriver/issues/489)

## [1.99.1](https://github.com/chris-yyau/busdriver/compare/v1.99.0...v1.99.1) (2026-07-25)


### Bug Fixes

* **ultraoracle:** inline --context instead of uploading, bound the pre-submission phase ([#490](https://github.com/chris-yyau/busdriver/issues/490)) ([#497](https://github.com/chris-yyau/busdriver/issues/497)) ([0bd0c5d](https://github.com/chris-yyau/busdriver/commit/0bd0c5dfe05c11492fca4fa9c55d1424e8722dc4)), closes [#458](https://github.com/chris-yyau/busdriver/issues/458)

# [1.99.0](https://github.com/chris-yyau/busdriver/compare/v1.98.4...v1.99.0) (2026-07-24)


### Features

* **council:** rename k3 auditor to Mechanism Witness, move to ultimate tier ([#494](https://github.com/chris-yyau/busdriver/issues/494)) ([71e7868](https://github.com/chris-yyau/busdriver/commit/71e7868fc053c52ccbe2057cc72b828e3a3307b5)), closes [#325](https://github.com/chris-yyau/busdriver/issues/325)

## [1.98.4](https://github.com/chris-yyau/busdriver/compare/v1.98.3...v1.98.4) (2026-07-24)


### Bug Fixes

* **pr-grind:** release stranded Devin review-once acks to none ([#489](https://github.com/chris-yyau/busdriver/issues/489)) ([#492](https://github.com/chris-yyau/busdriver/issues/492)) ([ff3c20a](https://github.com/chris-yyau/busdriver/commit/ff3c20a279785448c96728087faf73b2601e5c66))

## [1.98.3](https://github.com/chris-yyau/busdriver/compare/v1.98.2...v1.98.3) (2026-07-24)


### Bug Fixes

* **gate:** exempt deliberation dispatchers from design gate by path ([#484](https://github.com/chris-yyau/busdriver/issues/484)) ([#488](https://github.com/chris-yyau/busdriver/issues/488)) ([4788985](https://github.com/chris-yyau/busdriver/commit/478898564c032a45d4df8881b83cfe8fe1c5399b))

## [1.98.2](https://github.com/chris-yyau/busdriver/compare/v1.98.1...v1.98.2) (2026-07-24)


### Bug Fixes

* **blueprint-review:** inject [#458](https://github.com/chris-yyau/busdriver/issues/458)-salvaged ultra-oracle advisory on --claude-only re-run ([#486](https://github.com/chris-yyau/busdriver/issues/486)) ([#487](https://github.com/chris-yyau/busdriver/issues/487)) ([9ac3b7b](https://github.com/chris-yyau/busdriver/commit/9ac3b7b0944ab7d0421d1e6539201a39fbbfff25)), closes [#458-salvaged](https://github.com/chris-yyau/busdriver/issues/458-salvaged) [#458-salvaged](https://github.com/chris-yyau/busdriver/issues/458-salvaged) [#458-salvaged](https://github.com/chris-yyau/busdriver/issues/458-salvaged)
* **oracle:** wire completed-but-hung salvage into blocking consults ([#481](https://github.com/chris-yyau/busdriver/issues/481)) ([#485](https://github.com/chris-yyau/busdriver/issues/485)) ([40e3049](https://github.com/chris-yyau/busdriver/commit/40e3049daca37da44f2c1989ccbe0205e65aa2cb)), closes [#458](https://github.com/chris-yyau/busdriver/issues/458) [#458](https://github.com/chris-yyau/busdriver/issues/458)

## [1.98.1](https://github.com/chris-yyau/busdriver/compare/v1.98.0...v1.98.1) (2026-07-24)


### Bug Fixes

* **council:** harden UltraOracle consult — long-timeout doc + concurrency mutex ([#477](https://github.com/chris-yyau/busdriver/issues/477)) ([#483](https://github.com/chris-yyau/busdriver/issues/483)) ([0c6c971](https://github.com/chris-yyau/busdriver/commit/0c6c971676d48c7aba2f405c6e2729b450788d6f)), closes [#458](https://github.com/chris-yyau/busdriver/issues/458)

# [1.98.0](https://github.com/chris-yyau/busdriver/compare/v1.97.1...v1.98.0) (2026-07-24)


### Features

* **pr-grind:** post [@codex](https://github.com/codex) review at PR-create for Codex's full pre-merge window ([#473](https://github.com/chris-yyau/busdriver/issues/473)) ([#482](https://github.com/chris-yyau/busdriver/issues/482)) ([4d472d7](https://github.com/chris-yyau/busdriver/commit/4d472d7bbd1a75ed17701ae7a5271d9d5f84206f)), closes [#1](https://github.com/chris-yyau/busdriver/issues/1) [#416](https://github.com/chris-yyau/busdriver/issues/416)

## [1.97.1](https://github.com/chris-yyau/busdriver/compare/v1.97.0...v1.97.1) (2026-07-23)


### Bug Fixes

* **pr-grind:** contain gh routing in the clean-path Codex nudge ([#470](https://github.com/chris-yyau/busdriver/issues/470) P1) ([#474](https://github.com/chris-yyau/busdriver/issues/474)) ([8506e05](https://github.com/chris-yyau/busdriver/commit/8506e0583723f8c210fe8c7285f379fa9acc1a80)), closes [#467](https://github.com/chris-yyau/busdriver/issues/467) [#473](https://github.com/chris-yyau/busdriver/issues/473)

# [1.97.0](https://github.com/chris-yyau/busdriver/compare/v1.96.3...v1.97.0) (2026-07-23)


### Features

* **blueprint-review:** arbiter pin tracks driver model, opus floor (ADR 0025) ([#472](https://github.com/chris-yyau/busdriver/issues/472)) ([c756618](https://github.com/chris-yyau/busdriver/commit/c756618cee3c83c0af5ed34d88e4ee95618a5ee0))

## [1.96.3](https://github.com/chris-yyau/busdriver/compare/v1.96.2...v1.96.3) (2026-07-23)


### Bug Fixes

* **pr-grind:** hoist Codex none-grace nudge to the clean path ([#467](https://github.com/chris-yyau/busdriver/issues/467)) ([#470](https://github.com/chris-yyau/busdriver/issues/470)) ([5c6b409](https://github.com/chris-yyau/busdriver/commit/5c6b4097c1265fa21cab87e5cd3359f2ecca627b))

## [1.96.2](https://github.com/chris-yyau/busdriver/compare/v1.96.1...v1.96.2) (2026-07-23)


### Bug Fixes

* **deps:** bump js-yaml 4.2.0 → 4.3.0 (ReDoS, dev-only) ([#471](https://github.com/chris-yyau/busdriver/issues/471)) ([509a6f0](https://github.com/chris-yyau/busdriver/commit/509a6f0bf5e3d5c687d89cfb93339a7126aed164)), closes [#2](https://github.com/chris-yyau/busdriver/issues/2)

## [1.96.1](https://github.com/chris-yyau/busdriver/compare/v1.96.0...v1.96.1) (2026-07-23)


### Bug Fixes

* **ultra-oracle:** tab-status probe + target-id harvest for completed-but-hung consults ([#458](https://github.com/chris-yyau/busdriver/issues/458)) ([#465](https://github.com/chris-yyau/busdriver/issues/465)) ([6695c49](https://github.com/chris-yyau/busdriver/commit/6695c49cdb697c0eede5291a66ce183ecee09bd7)), closes [#460](https://github.com/chris-yyau/busdriver/issues/460)

# [1.96.0](https://github.com/chris-yyau/busdriver/compare/v1.95.14...v1.96.0) (2026-07-23)


### Features

* **pre-merge:** ADR 0024 — non-gating missing-Codex advisory on allow paths ([#461](https://github.com/chris-yyau/busdriver/issues/461)) ([e1376a9](https://github.com/chris-yyau/busdriver/commit/e1376a97206373824141836e53abea38c7624646)), closes [#450](https://github.com/chris-yyau/busdriver/issues/450) [#444](https://github.com/chris-yyau/busdriver/issues/444) [#native](https://github.com/chris-yyau/busdriver/issues/native)

## [1.95.14](https://github.com/chris-yyau/busdriver/compare/v1.95.13...v1.95.14) (2026-07-22)


### Bug Fixes

* **ultra-oracle:** salvage + watchdog for completed-but-hung oracle browser consults ([#458](https://github.com/chris-yyau/busdriver/issues/458)) ([#460](https://github.com/chris-yyau/busdriver/issues/460)) ([fdb84c1](https://github.com/chris-yyau/busdriver/commit/fdb84c1fee729133e6ed0484924f24b0665e0418))

## [1.95.13](https://github.com/chris-yyau/busdriver/compare/v1.95.12...v1.95.13) (2026-07-22)


### Bug Fixes

* **design-review:** resolve relative file_path against payload cwd in detector ([#448](https://github.com/chris-yyau/busdriver/issues/448)) ([#456](https://github.com/chris-yyau/busdriver/issues/456)) ([039e681](https://github.com/chris-yyau/busdriver/commit/039e681cd32858b8b90b31251e574c900efe6da6))

## [1.95.12](https://github.com/chris-yyau/busdriver/compare/v1.95.11...v1.95.12) (2026-07-22)


### Bug Fixes

* **freeze-guard:** repo-relative anchoring for docs/ and .claude/ arms (+ cwd join) ([#375](https://github.com/chris-yyau/busdriver/issues/375)) ([#457](https://github.com/chris-yyau/busdriver/issues/457)) ([2c8638f](https://github.com/chris-yyau/busdriver/commit/2c8638fcec356f0c743362be71b8a5d8485b8ea5)), closes [170/#126](https://github.com/chris-yyau/busdriver/issues/126) [#369](https://github.com/chris-yyau/busdriver/issues/369)

## [1.95.11](https://github.com/chris-yyau/busdriver/compare/v1.95.10...v1.95.11) (2026-07-22)


### Bug Fixes

* **resolve-cli:** restrict opencode to Auditor-only roles ([#436](https://github.com/chris-yyau/busdriver/issues/436)) ([#455](https://github.com/chris-yyau/busdriver/issues/455)) ([1fc85e4](https://github.com/chris-yyau/busdriver/commit/1fc85e46e2892ba219fd685bff20d611a75846bf)), closes [#435](https://github.com/chris-yyau/busdriver/issues/435)

## [1.95.10](https://github.com/chris-yyau/busdriver/compare/v1.95.9...v1.95.10) (2026-07-22)


### Bug Fixes

* **design-review:** strip PASS on Write of a reviewed doc — no stale-PASS-with-token ([#449](https://github.com/chris-yyau/busdriver/issues/449)) ([#452](https://github.com/chris-yyau/busdriver/issues/452)) ([0594830](https://github.com/chris-yyau/busdriver/commit/059483024a9c9e423556715016d44b93237e4474)), closes [#347](https://github.com/chris-yyau/busdriver/issues/347)

## [1.95.9](https://github.com/chris-yyau/busdriver/compare/v1.95.8...v1.95.9) (2026-07-21)


### Bug Fixes

* **voices:** give advisory Auditor (k3) its own budget, not a 20s tail ([#453](https://github.com/chris-yyau/busdriver/issues/453)) ([9660d98](https://github.com/chris-yyau/busdriver/commit/9660d98912642e9dd40d2a2d51d00c5517d340ad)), closes [#435](https://github.com/chris-yyau/busdriver/issues/435)

## [1.95.8](https://github.com/chris-yyau/busdriver/compare/v1.95.7...v1.95.8) (2026-07-21)


### Bug Fixes

* **design-review:** close [#347](https://github.com/chris-yyau/busdriver/issues/347) items 4/5/6 (item 4 payload-cwd fail-open) ([#451](https://github.com/chris-yyau/busdriver/issues/451)) ([a731c6d](https://github.com/chris-yyau/busdriver/commit/a731c6df04835733394e220a08c3222ac4cfab4d)), closes [#346](https://github.com/chris-yyau/busdriver/issues/346)

## [1.95.7](https://github.com/chris-yyau/busdriver/compare/v1.95.6...v1.95.7) (2026-07-21)


### Bug Fixes

* **design-review:** unify detector onto gate's physical (realpath) grammar ([#446](https://github.com/chris-yyau/busdriver/issues/446)) ([#448](https://github.com/chris-yyau/busdriver/issues/448)) ([cafbb1b](https://github.com/chris-yyau/busdriver/commit/cafbb1bb91429f58c31973fe4901d97fe581fbc7))

## [1.95.6](https://github.com/chris-yyau/busdriver/compare/v1.95.5...v1.95.6) (2026-07-21)


### Bug Fixes

* **design-review:** fail-closed pre-arm + best-effort Bash cd resolution ([#347](https://github.com/chris-yyau/busdriver/issues/347) items 1&2) ([#444](https://github.com/chris-yyau/busdriver/issues/444)) ([1849434](https://github.com/chris-yyau/busdriver/commit/1849434e1a4a227a07f1d3275a28fbcc271d5677)), closes [#346](https://github.com/chris-yyau/busdriver/issues/346)

## [1.95.5](https://github.com/chris-yyau/busdriver/compare/v1.95.4...v1.95.5) (2026-07-20)


### Performance Improvements

* **cli:** cap agy --version probe at 2s so a stall adds +2s not +5s ([#423](https://github.com/chris-yyau/busdriver/issues/423)) ([#443](https://github.com/chris-yyau/busdriver/issues/443)) ([0035cf0](https://github.com/chris-yyau/busdriver/commit/0035cf06f2e1bab2080205e95aa847a91d91ed8d))

## [1.95.4](https://github.com/chris-yyau/busdriver/compare/v1.95.3...v1.95.4) (2026-07-20)


### Bug Fixes

* **blueprint-review:** unblock headless agy reviewer so it reaches FULL 3/3 ([#424](https://github.com/chris-yyau/busdriver/issues/424)) ([#441](https://github.com/chris-yyau/busdriver/issues/441)) ([e4ad78c](https://github.com/chris-yyau/busdriver/commit/e4ad78c20447e4029cd17d297052c0b5e9c84330))

## [1.95.3](https://github.com/chris-yyau/busdriver/compare/v1.95.2...v1.95.3) (2026-07-20)


### Bug Fixes

* **litmus:** pin PR diff-hash to deterministic flags so writer/gate agree ([#438](https://github.com/chris-yyau/busdriver/issues/438)) ([#440](https://github.com/chris-yyau/busdriver/issues/440)) ([951ca47](https://github.com/chris-yyau/busdriver/commit/951ca4797045475bf789aaf25f42e398233404a6))

## [1.95.2](https://github.com/chris-yyau/busdriver/compare/v1.95.1...v1.95.2) (2026-07-20)


### Bug Fixes

* **careful-guard:** warn when rm-extraction truncates at the depth bound ([#377](https://github.com/chris-yyau/busdriver/issues/377)) ([#439](https://github.com/chris-yyau/busdriver/issues/439)) ([5a7f3a5](https://github.com/chris-yyau/busdriver/commit/5a7f3a54d91889057244bcd56971f47833140b5f)), closes [#426](https://github.com/chris-yyau/busdriver/issues/426)

## [1.95.1](https://github.com/chris-yyau/busdriver/compare/v1.95.0...v1.95.1) (2026-07-20)


### Bug Fixes

* **litmus:** gate the commit short-circuit on passive paths, not diff size ([#415](https://github.com/chris-yyau/busdriver/issues/415)) ([#437](https://github.com/chris-yyau/busdriver/issues/437)) ([dbf29c0](https://github.com/chris-yyau/busdriver/commit/dbf29c02cb4580bc79ab18e8f69b328dceb0d388))

# [1.95.0](https://github.com/chris-yyau/busdriver/compare/v1.94.7...v1.95.0) (2026-07-20)


### Features

* **voices:** add opencode/kimi-k3 "Auditor" as an advisory review voice ([#435](https://github.com/chris-yyau/busdriver/issues/435)) ([99c6101](https://github.com/chris-yyau/busdriver/commit/99c61017d486617cab3948023dfd47a8e561ab80))

## [1.94.7](https://github.com/chris-yyau/busdriver/compare/v1.94.6...v1.94.7) (2026-07-20)


### Bug Fixes

* **gates:** count merges by command word so prose about the gate stops blocking ([#426](https://github.com/chris-yyau/busdriver/issues/426)) ([#431](https://github.com/chris-yyau/busdriver/issues/431)) ([b44d71a](https://github.com/chris-yyau/busdriver/commit/b44d71a72288b8ba316dbd946ee8dff39c7a83dd))

## [1.94.6](https://github.com/chris-yyau/busdriver/compare/v1.94.5...v1.94.6) (2026-07-19)


### Bug Fixes

* **pr-grind:** bind merge to the classified HEAD via --match-head-commit ([#429](https://github.com/chris-yyau/busdriver/issues/429)) ([136af68](https://github.com/chris-yyau/busdriver/commit/136af6875f5148e8e6acc316796a636b2e14bda7)), closes [#420](https://github.com/chris-yyau/busdriver/issues/420) [#427](https://github.com/chris-yyau/busdriver/issues/427) [#427](https://github.com/chris-yyau/busdriver/issues/427)

## [1.94.5](https://github.com/chris-yyau/busdriver/compare/v1.94.4...v1.94.5) (2026-07-19)


### Bug Fixes

* **pr-grind:** fail-CLOSED worktree resolution in Step 0 ([#421](https://github.com/chris-yyau/busdriver/issues/421)) ([#430](https://github.com/chris-yyau/busdriver/issues/430)) ([6a861fd](https://github.com/chris-yyau/busdriver/commit/6a861fd5fa40bbf04f341b1b70cb81bc5b902a67))

## [1.94.4](https://github.com/chris-yyau/busdriver/compare/v1.94.3...v1.94.4) (2026-07-19)


### Bug Fixes

* **pr-grind:** poll for Codex first engagement instead of a blind 20s sleep ([#420](https://github.com/chris-yyau/busdriver/issues/420)) ([#428](https://github.com/chris-yyau/busdriver/issues/428)) ([81003cb](https://github.com/chris-yyau/busdriver/commit/81003cb883db307e173e0fb53c72987598624413)), closes [409/#390](https://github.com/chris-yyau/busdriver/issues/390) [#419](https://github.com/chris-yyau/busdriver/issues/419) [#413](https://github.com/chris-yyau/busdriver/issues/413) [409/#390](https://github.com/chris-yyau/busdriver/issues/390) [#413](https://github.com/chris-yyau/busdriver/issues/413)

## [1.94.3](https://github.com/chris-yyau/busdriver/compare/v1.94.2...v1.94.3) (2026-07-18)


### Bug Fixes

* **cli:** make stdin mode an argument — env could starve every reviewer ([#422](https://github.com/chris-yyau/busdriver/issues/422)) ([4c4c97a](https://github.com/chris-yyau/busdriver/commit/4c4c97aadf8cb26ce7b58ed2beb7b3b425c2e2fb)), closes [#412](https://github.com/chris-yyau/busdriver/issues/412) [#325](https://github.com/chris-yyau/busdriver/issues/325)

## [1.94.2](https://github.com/chris-yyau/busdriver/compare/v1.94.1...v1.94.2) (2026-07-18)


### Bug Fixes

* **cli:** deliver agy prompts via argv — --print /dev/stdin broke on 1.1.x ([#412](https://github.com/chris-yyau/busdriver/issues/412)) ([a3049ec](https://github.com/chris-yyau/busdriver/commit/a3049ec110f203e327669989073efca273a112e2)), closes [#325](https://github.com/chris-yyau/busdriver/issues/325)

## [1.94.1](https://github.com/chris-yyau/busdriver/compare/v1.94.0...v1.94.1) (2026-07-18)


### Bug Fixes

* **hooks:** stop re-importing GH_REPO/GH_HOST into the codex nudge ([#416](https://github.com/chris-yyau/busdriver/issues/416)) ([#419](https://github.com/chris-yyau/busdriver/issues/419)) ([f71912d](https://github.com/chris-yyau/busdriver/commit/f71912d693edd340873581231e4f52cccdfcf235))

# [1.94.0](https://github.com/chris-yyau/busdriver/compare/v1.93.11...v1.94.0) (2026-07-18)


### Features

* **design-clear:** audited operator release of one design-review token ([#405](https://github.com/chris-yyau/busdriver/issues/405)) ([#413](https://github.com/chris-yyau/busdriver/issues/413)) ([061cdc1](https://github.com/chris-yyau/busdriver/commit/061cdc19656ef14d66b7af33b7ad4ca76e9847f5))

## [1.93.11](https://github.com/chris-yyau/busdriver/compare/v1.93.10...v1.93.11) (2026-07-18)


### Bug Fixes

* **ultraoracle:** attach to a running Chrome instead of launching one (ADR 0020) ([#409](https://github.com/chris-yyau/busdriver/issues/409)) ([f07568e](https://github.com/chris-yyau/busdriver/commit/f07568e2e1efcf781092b481a59489e582c9e5c4))

## [1.93.10](https://github.com/chris-yyau/busdriver/compare/v1.93.9...v1.93.10) (2026-07-18)


### Bug Fixes

* **codex-nudge:** fire none-nudge on rule-compliant pr-grind merges (ADR 0018) ([#406](https://github.com/chris-yyau/busdriver/issues/406)) ([33eb0e2](https://github.com/chris-yyau/busdriver/commit/33eb0e202b41254c59740d63ebbf23519253d5a5)), closes [#403](https://github.com/chris-yyau/busdriver/issues/403) [#403-shape](https://github.com/chris-yyau/busdriver/issues/403-shape) [#2](https://github.com/chris-yyau/busdriver/issues/2) [#3](https://github.com/chris-yyau/busdriver/issues/3)

## [1.93.9](https://github.com/chris-yyau/busdriver/compare/v1.93.8...v1.93.9) (2026-07-18)


### Bug Fixes

* **litmus:** default review timeout under the harness Bash cap ([#368](https://github.com/chris-yyau/busdriver/issues/368)) ([#403](https://github.com/chris-yyau/busdriver/issues/403)) ([57daf34](https://github.com/chris-yyau/busdriver/commit/57daf34f22c0eccbbd296e13555efc9a86c50378)), closes [#363](https://github.com/chris-yyau/busdriver/issues/363)

## [1.93.8](https://github.com/chris-yyau/busdriver/compare/v1.93.7...v1.93.8) (2026-07-17)


### Bug Fixes

* P1 triage — unpin stale codex model ([#331](https://github.com/chris-yyau/busdriver/issues/331)) + correct [update-merge] rationale ([#354](https://github.com/chris-yyau/busdriver/issues/354)) ([#401](https://github.com/chris-yyau/busdriver/issues/401)) ([a21a5a3](https://github.com/chris-yyau/busdriver/commit/a21a5a3aa0e39d5b5a4cf5afc22c0ed0f301ddcf)), closes [#361](https://github.com/chris-yyau/busdriver/issues/361) [#81](https://github.com/chris-yyau/busdriver/issues/81)

## [1.93.7](https://github.com/chris-yyau/busdriver/compare/v1.93.6...v1.93.7) (2026-07-17)


### Bug Fixes

* **codex-nudge:** bounded retry closes single-transient silent-skip on inline/admin merges ([#398](https://github.com/chris-yyau/busdriver/issues/398)) ([#402](https://github.com/chris-yyau/busdriver/issues/402)) ([3ec374b](https://github.com/chris-yyau/busdriver/commit/3ec374b853c80e91e9917f80aa7aa692c5c1de4e))

## [1.93.6](https://github.com/chris-yyau/busdriver/compare/v1.93.5...v1.93.6) (2026-07-17)


### Bug Fixes

* **security:** bump semgrep 1.170.0 and zizmor 1.27.0 ([#400](https://github.com/chris-yyau/busdriver/issues/400)) ([7cc6c3f](https://github.com/chris-yyau/busdriver/commit/7cc6c3f813d414eac4b030d1ce0cb7f5e267eb7f))

## [1.93.5](https://github.com/chris-yyau/busdriver/compare/v1.93.4...v1.93.5) (2026-07-17)


### Bug Fixes

* **codex-nudge:** harden none-check jq against ghost/malformed reviewers ([#397](https://github.com/chris-yyau/busdriver/issues/397)) ([5b65f9d](https://github.com/chris-yyau/busdriver/commit/5b65f9da1e5e773040676432fd1126a83c281214))

## [1.93.4](https://github.com/chris-yyau/busdriver/compare/v1.93.3...v1.93.4) (2026-07-17)


### Bug Fixes

* **gates:** dedup the unreviewed-commit audit so real gate-misses are visible ([#352](https://github.com/chris-yyau/busdriver/issues/352)) ([#395](https://github.com/chris-yyau/busdriver/issues/395)) ([d7fda4f](https://github.com/chris-yyau/busdriver/commit/d7fda4ff84baee794e9fdc15d3942fad8dffbbe5)), closes [#385](https://github.com/chris-yyau/busdriver/issues/385)
* **litmus:** render review prompt in one literal pass (bash 5.2 ampersand + token collision) ([#396](https://github.com/chris-yyau/busdriver/issues/396)) ([51a570d](https://github.com/chris-yyau/busdriver/commit/51a570dd0905d2a995e80af25509146264c46441)), closes [#393](https://github.com/chris-yyau/busdriver/issues/393) [#393](https://github.com/chris-yyau/busdriver/issues/393)

## [1.93.3](https://github.com/chris-yyau/busdriver/compare/v1.93.2...v1.93.3) (2026-07-17)


### Bug Fixes

* **gate:** surface arming worktree in design-review block message ([#356](https://github.com/chris-yyau/busdriver/issues/356)) ([#391](https://github.com/chris-yyau/busdriver/issues/391)) ([6f3a1eb](https://github.com/chris-yyau/busdriver/commit/6f3a1eba2f206014d2ae538bbdbff691dd3415b2))

## [1.93.2](https://github.com/chris-yyau/busdriver/compare/v1.93.1...v1.93.2) (2026-07-17)


### Bug Fixes

* **pr-grind:** fire the Codex none-nudge hook on real multi-line merges ([#390](https://github.com/chris-yyau/busdriver/issues/390)) ([6b856a6](https://github.com/chris-yyau/busdriver/commit/6b856a6e937a97149dbe87de0b77d82f18f20280)), closes [#pr-view](https://github.com/chris-yyau/busdriver/issues/pr-view) [98/#102](https://github.com/chris-yyau/busdriver/issues/102)

## [1.93.1](https://github.com/chris-yyau/busdriver/compare/v1.93.0...v1.93.1) (2026-07-17)


### Bug Fixes

* **gate-lib:** silence SC2015 in resolve-repo-dir common-dir probe ([#389](https://github.com/chris-yyau/busdriver/issues/389)) ([cb35d09](https://github.com/chris-yyau/busdriver/commit/cb35d092ae84a6edc5882c47ae5e8a51584e2ff4))

# [1.93.0](https://github.com/chris-yyau/busdriver/compare/v1.92.7...v1.93.0) (2026-07-17)


### Features

* **pr-grind:** re-add greptile-apps as 5th gated ack-bot ([#388](https://github.com/chris-yyau/busdriver/issues/388)) ([6866ea0](https://github.com/chris-yyau/busdriver/commit/6866ea01a4302c7ddf4ae141230d4754fc88be11)), closes [#179](https://github.com/chris-yyau/busdriver/issues/179) [#174](https://github.com/chris-yyau/busdriver/issues/174)

## [1.92.7](https://github.com/chris-yyau/busdriver/compare/v1.92.6...v1.92.7) (2026-07-17)


### Bug Fixes

* **litmus:** make the mode guard and the timeout docs tell the truth ([#363](https://github.com/chris-yyau/busdriver/issues/363)) ([#370](https://github.com/chris-yyau/busdriver/issues/370)) ([f0cef0f](https://github.com/chris-yyau/busdriver/commit/f0cef0f646f6534f2f1e4c6b710f53ce518a28a2)), closes [#368](https://github.com/chris-yyau/busdriver/issues/368) [#368](https://github.com/chris-yyau/busdriver/issues/368) [#368](https://github.com/chris-yyau/busdriver/issues/368) [#368](https://github.com/chris-yyau/busdriver/issues/368)

## [1.92.6](https://github.com/chris-yyau/busdriver/compare/v1.92.5...v1.92.6) (2026-07-17)


### Bug Fixes

* **design-gate:** refuse to authorize implementation on DEGRADED coverage ([#355](https://github.com/chris-yyau/busdriver/issues/355)) ([#387](https://github.com/chris-yyau/busdriver/issues/387)) ([e95777e](https://github.com/chris-yyau/busdriver/commit/e95777e3d4392290d5fd62f8975568fcb6806823))

## [1.92.5](https://github.com/chris-yyau/busdriver/compare/v1.92.4...v1.92.5) (2026-07-17)


### Bug Fixes

* **litmus:** retry the captured PR backstop on transient failures ([#382](https://github.com/chris-yyau/busdriver/issues/382)) ([de387d6](https://github.com/chris-yyau/busdriver/commit/de387d60c0271f48e14ee9220a94018c6c552fa2))

## [1.92.4](https://github.com/chris-yyau/busdriver/compare/v1.92.3...v1.92.4) (2026-07-17)


### Bug Fixes

* **hooks:** await async run() + fail-closed missing-hookId for blocking gates ([#385](https://github.com/chris-yyau/busdriver/issues/385)) ([453b3e1](https://github.com/chris-yyau/busdriver/commit/453b3e1b066685efaf6eaaaa4314d82a6fc61aec)), closes [#349](https://github.com/chris-yyau/busdriver/issues/349)

## [1.92.3](https://github.com/chris-yyau/busdriver/compare/v1.92.2...v1.92.3) (2026-07-17)


### Bug Fixes

* **gates:** harden block_emit JSON fallback when jq is absent ([#381](https://github.com/chris-yyau/busdriver/issues/381)) ([990ffa5](https://github.com/chris-yyau/busdriver/commit/990ffa586b8e7491b99877fb635af4e69287439a))

## [1.92.2](https://github.com/chris-yyau/busdriver/compare/v1.92.1...v1.92.2) (2026-07-17)


### Bug Fixes

* **gates:** exempt docs/specs and match doc exemptions post-normalization ([#369](https://github.com/chris-yyau/busdriver/issues/369)) ([63cb759](https://github.com/chris-yyau/busdriver/commit/63cb759f2c8b09fbb3d60fe14245c743d54ef804)), closes [#359](https://github.com/chris-yyau/busdriver/issues/359) [#359](https://github.com/chris-yyau/busdriver/issues/359) [#360](https://github.com/chris-yyau/busdriver/issues/360)

## [1.92.1](https://github.com/chris-yyau/busdriver/compare/v1.92.0...v1.92.1) (2026-07-17)


### Bug Fixes

* **careful-guard:** judge every rm in a chain, not just the last ([#376](https://github.com/chris-yyau/busdriver/issues/376)) ([6627c40](https://github.com/chris-yyau/busdriver/commit/6627c40063d8809a1851d306a6b909133c3dbe3f))

# [1.92.0](https://github.com/chris-yyau/busdriver/compare/v1.91.18...v1.92.0) (2026-07-17)


### Features

* **litmus:** captured backstop dispatch (--run-backstop) + reduce forge surface ([#374](https://github.com/chris-yyau/busdriver/issues/374)) ([ac9a8c1](https://github.com/chris-yyau/busdriver/commit/ac9a8c149acf02c9b96a85951029c6eb8faac628)), closes [#350](https://github.com/chris-yyau/busdriver/issues/350) [#350](https://github.com/chris-yyau/busdriver/issues/350)

## [1.91.18](https://github.com/chris-yyau/busdriver/compare/v1.91.17...v1.91.18) (2026-07-17)


### Bug Fixes

* **gates:** detect commands inside process substitutions ([#372](https://github.com/chris-yyau/busdriver/issues/372)) ([3a379c5](https://github.com/chris-yyau/busdriver/commit/3a379c5899211bd012c2584286e032447af4600f)), closes [358/#371](https://github.com/chris-yyau/busdriver/issues/371)

## [1.91.17](https://github.com/chris-yyau/busdriver/compare/v1.91.16...v1.91.17) (2026-07-17)


### Bug Fixes

* **gates:** strip bash line continuations before command detection ([#371](https://github.com/chris-yyau/busdriver/issues/371)) ([967ede0](https://github.com/chris-yyau/busdriver/commit/967ede069555e9ba915bc46919ae990e4f0d0cdf)), closes [#358](https://github.com/chris-yyau/busdriver/issues/358)

## [1.91.16](https://github.com/chris-yyau/busdriver/compare/v1.91.15...v1.91.16) (2026-07-17)


### Bug Fixes

* **gates:** tell the truth when an unparseable command mentions a marker ([#365](https://github.com/chris-yyau/busdriver/issues/365)) ([#367](https://github.com/chris-yyau/busdriver/issues/367)) ([4c3a17f](https://github.com/chris-yyau/busdriver/commit/4c3a17fcd0700f033492ebd0a4e09e199b5b4f3b))

## [1.91.15](https://github.com/chris-yyau/busdriver/compare/v1.91.14...v1.91.15) (2026-07-17)


### Bug Fixes

* **ack-ledger:** fail closed when the ledger cannot decide ([#364](https://github.com/chris-yyau/busdriver/issues/364)) ([#366](https://github.com/chris-yyau/busdriver/issues/366)) ([f6245ee](https://github.com/chris-yyau/busdriver/commit/f6245eeb4a8a909087ebb24142f10b603717cf00)), closes [#353](https://github.com/chris-yyau/busdriver/issues/353) [#294](https://github.com/chris-yyau/busdriver/issues/294)

## [1.91.14](https://github.com/chris-yyau/busdriver/compare/v1.91.13...v1.91.14) (2026-07-16)


### Bug Fixes

* **gates:** close interpreter-payload evasions in the shared detector ([#358](https://github.com/chris-yyau/busdriver/issues/358)) ([8995d0d](https://github.com/chris-yyau/busdriver/commit/8995d0d6e25c24bafb36698c3cbfd039cd0bd6ea)), closes [#336](https://github.com/chris-yyau/busdriver/issues/336)

## [1.91.13](https://github.com/chris-yyau/busdriver/compare/v1.91.12...v1.91.13) (2026-07-16)


### Bug Fixes

* **ack-ledger:** close Tier E success-status fail-open on rate-limited bots ([#361](https://github.com/chris-yyau/busdriver/issues/361)) ([350d337](https://github.com/chris-yyau/busdriver/commit/350d3372cb4a626685621e7e92949e2f2b98a4ec)), closes [#81](https://github.com/chris-yyau/busdriver/issues/81) [#294](https://github.com/chris-yyau/busdriver/issues/294) [#294](https://github.com/chris-yyau/busdriver/issues/294) [#294](https://github.com/chris-yyau/busdriver/issues/294) [#353](https://github.com/chris-yyau/busdriver/issues/353) [#353](https://github.com/chris-yyau/busdriver/issues/353) [#353](https://github.com/chris-yyau/busdriver/issues/353) [#294](https://github.com/chris-yyau/busdriver/issues/294)

## [1.91.12](https://github.com/chris-yyau/busdriver/compare/v1.91.11...v1.91.12) (2026-07-16)


### Bug Fixes

* **gates:** strip CR so the live server-clock path stops returning empty ([#362](https://github.com/chris-yyau/busdriver/issues/362)) ([f973f9b](https://github.com/chris-yyau/busdriver/commit/f973f9bead6548a5571464d00a92c14adad7042b)), closes [#300](https://github.com/chris-yyau/busdriver/issues/300) [#305](https://github.com/chris-yyau/busdriver/issues/305) [#314](https://github.com/chris-yyau/busdriver/issues/314) [#332](https://github.com/chris-yyau/busdriver/issues/332)

## [1.91.11](https://github.com/chris-yyau/busdriver/compare/v1.91.10...v1.91.11) (2026-07-16)


### Bug Fixes

* **manifest:** repoint test-setup doc entries after the [#357](https://github.com/chris-yyau/busdriver/issues/357) move ([#360](https://github.com/chris-yyau/busdriver/issues/360)) ([ee8f495](https://github.com/chris-yyau/busdriver/commit/ee8f4953759b4a26d0ed487e0059d494dd7b5ca4))

## [1.91.10](https://github.com/chris-yyau/busdriver/compare/v1.91.9...v1.91.10) (2026-07-16)


### Bug Fixes

* **docs:** complete the specs move — repair broken refs and skill paths ([#359](https://github.com/chris-yyau/busdriver/issues/359)) ([d68b422](https://github.com/chris-yyau/busdriver/commit/d68b42238ce179c6048519e88de61613fa17e1cf))

## [1.91.9](https://github.com/chris-yyau/busdriver/compare/v1.91.8...v1.91.9) (2026-07-15)


### Bug Fixes

* **gates:** contain pure-block node hooks via sanitized-node.sh (Task 3) ([#349](https://github.com/chris-yyau/busdriver/issues/349)) ([c0ffeb7](https://github.com/chris-yyau/busdriver/commit/c0ffeb718b9f5234acbbee85a6ea95e2a425b924))

## [1.91.8](https://github.com/chris-yyau/busdriver/compare/v1.91.7...v1.91.8) (2026-07-15)


### Bug Fixes

* **gates:** worktree-safe design-review marker via immutable per-arming tokens ([#346](https://github.com/chris-yyau/busdriver/issues/346)) ([3fef25a](https://github.com/chris-yyau/busdriver/commit/3fef25a0df2584a24b87e977bf3f9a96686fc9c3))

## [1.91.7](https://github.com/chris-yyau/busdriver/compare/v1.91.6...v1.91.7) (2026-07-14)


### Bug Fixes

* **hooks:** resolve Opus 4.x family to 1M window in strategic-compact ([#345](https://github.com/chris-yyau/busdriver/issues/345)) ([d2286a7](https://github.com/chris-yyau/busdriver/commit/d2286a75acfa58039dc716c0777ab246556815f4)), closes [#343](https://github.com/chris-yyau/busdriver/issues/343) [pre-#343](https://github.com/pre-/issues/343)

## [1.91.6](https://github.com/chris-yyau/busdriver/compare/v1.91.5...v1.91.6) (2026-07-14)


### Bug Fixes

* **pr-grind:** deterministic PreToolUse hook for the Codex none-nudge ([#344](https://github.com/chris-yyau/busdriver/issues/344)) ([9e61448](https://github.com/chris-yyau/busdriver/commit/9e6144818cb4c282267d84d9a61e23795291b659)), closes [335-#342](https://github.com/335-/issues/342) [#335](https://github.com/chris-yyau/busdriver/issues/335)

## [1.91.5](https://github.com/chris-yyau/busdriver/compare/v1.91.4...v1.91.5) (2026-07-13)


### Bug Fixes

* **hooks:** correct strategic-compact window for bare opus-4 model id ([#343](https://github.com/chris-yyau/busdriver/issues/343)) ([fb348f8](https://github.com/chris-yyau/busdriver/commit/fb348f8161c82e77814204ec622361c1d92dee5e)), closes [#2290](https://github.com/chris-yyau/busdriver/issues/2290)

## [1.91.4](https://github.com/chris-yyau/busdriver/compare/v1.91.3...v1.91.4) (2026-07-13)


### Bug Fixes

* **ultra-oracle:** pass --force to bypass oracle's stale duplicate-prompt guard ([#333](https://github.com/chris-yyau/busdriver/issues/333)) ([#342](https://github.com/chris-yyau/busdriver/issues/342)) ([88a80f6](https://github.com/chris-yyau/busdriver/commit/88a80f6d297d79c57a65de2a53380f8e78e62adf))

## [1.91.3](https://github.com/chris-yyau/busdriver/compare/v1.91.2...v1.91.3) (2026-07-13)


### Bug Fixes

* **ultra-oracle:** delegate to oracle serve when Chrome blocks cookie decryption + surface failures ([#340](https://github.com/chris-yyau/busdriver/issues/340)) ([#341](https://github.com/chris-yyau/busdriver/issues/341)) ([3eeba7f](https://github.com/chris-yyau/busdriver/commit/3eeba7faa432824a461ff28526effc68ed2a08df))

## [1.91.2](https://github.com/chris-yyau/busdriver/compare/v1.91.1...v1.91.2) (2026-07-13)


### Bug Fixes

* **gates:** shared quote-aware git/gh command detector (fail-open hardening) ([#336](https://github.com/chris-yyau/busdriver/issues/336)) ([eae6149](https://github.com/chris-yyau/busdriver/commit/eae6149b30f5c91482cbe0b1567fb8aca2bebe32))

## [1.91.1](https://github.com/chris-yyau/busdriver/compare/v1.91.0...v1.91.1) (2026-07-13)


### Bug Fixes

* **security:** always run trivy on PRs + pin scanners ([#335](https://github.com/chris-yyau/busdriver/issues/335)) ([dc9d8fe](https://github.com/chris-yyau/busdriver/commit/dc9d8fe8f54d90e94f4da99215d979ac8a8564df))

# [1.91.0](https://github.com/chris-yyau/busdriver/compare/v1.90.0...v1.91.0) (2026-07-11)


### Features

* **pr-grind:** hardened bulk advisory-downgrade enroller ([#326](https://github.com/chris-yyau/busdriver/issues/326)) ([#332](https://github.com/chris-yyau/busdriver/issues/332)) ([6f3d88f](https://github.com/chris-yyau/busdriver/commit/6f3d88f88aa7d81fc3d6f64d15346f2a1caa4f41)), closes [#314](https://github.com/chris-yyau/busdriver/issues/314)

# [1.90.0](https://github.com/chris-yyau/busdriver/compare/v1.89.2...v1.90.0) (2026-07-11)


### Features

* **pr-grind:** auto-detect Codex-active repos for the none-nudge ([#320](https://github.com/chris-yyau/busdriver/issues/320), [#327](https://github.com/chris-yyau/busdriver/issues/327)) ([#330](https://github.com/chris-yyau/busdriver/issues/330)) ([f5abd07](https://github.com/chris-yyau/busdriver/commit/f5abd07ae923e2d238ef90c4ab9af8124315e1cd)), closes [#325](https://github.com/chris-yyau/busdriver/issues/325)

## [1.89.2](https://github.com/chris-yyau/busdriver/compare/v1.89.1...v1.89.2) (2026-07-11)


### Bug Fixes

* **hooks:** contain gate env injection from committed settings.json ([#325](https://github.com/chris-yyau/busdriver/issues/325)) ([#329](https://github.com/chris-yyau/busdriver/issues/329)) ([55db7d1](https://github.com/chris-yyau/busdriver/commit/55db7d1e92905162bda4141b35e582c443061ec3))

## [1.89.1](https://github.com/chris-yyau/busdriver/compare/v1.89.0...v1.89.1) (2026-07-10)


### Performance Improvements

* inject condensed orchestrator brief at sessionstart instead of full skill ([#324](https://github.com/chris-yyau/busdriver/issues/324)) ([67d6c77](https://github.com/chris-yyau/busdriver/commit/67d6c77eaf5242dea562c95c2c02d2ef129db7cb)), closes [#309](https://github.com/chris-yyau/busdriver/issues/309)

# [1.89.0](https://github.com/chris-yyau/busdriver/compare/v1.88.1...v1.89.0) (2026-07-10)


### Features

* **pr-grind:** per-repo advisory-bot stale-ack downgrade opt-in ([#314](https://github.com/chris-yyau/busdriver/issues/314)) ([9ed5e23](https://github.com/chris-yyau/busdriver/commit/9ed5e2358efba1bdfa98906145f1f3c5d60ebe76))

## [1.88.1](https://github.com/chris-yyau/busdriver/compare/v1.88.0...v1.88.1) (2026-07-10)


### Bug Fixes

* **blueprint-review:** correct stale advisory name ORACLE-MAX -> ULTRA-ORACLE ([#323](https://github.com/chris-yyau/busdriver/issues/323)) ([31c1b6a](https://github.com/chris-yyau/busdriver/commit/31c1b6aab6d94eb6e5d6b95d6acf064377da517b)), closes [#322](https://github.com/chris-yyau/busdriver/issues/322)

# [1.88.0](https://github.com/chris-yyau/busdriver/compare/v1.87.1...v1.88.0) (2026-07-10)


### Features

* **writing-plans:** ultra-oracle plan advisory + de-version oracle prose ([#322](https://github.com/chris-yyau/busdriver/issues/322)) ([ca18d29](https://github.com/chris-yyau/busdriver/commit/ca18d2994235d561dac0ae5a4c1d889d58cbe2c2))

## [1.87.1](https://github.com/chris-yyau/busdriver/compare/v1.87.0...v1.87.1) (2026-07-10)


### Bug Fixes

* **rules:** sweep dangling rules/<lang>/ pointers (retired by [#315](https://github.com/chris-yyau/busdriver/issues/315) + pre-existing typos) ([#319](https://github.com/chris-yyau/busdriver/issues/319)) ([b239865](https://github.com/chris-yyau/busdriver/commit/b23986517744cdace99bde01cb533615f5e19f17)), closes [#316](https://github.com/chris-yyau/busdriver/issues/316)

# [1.87.0](https://github.com/chris-yyau/busdriver/compare/v1.86.1...v1.87.0) (2026-07-10)


### Features

* **rules:** retire 70 vendored ECC rules; own a tiny hand-written canon ([#315](https://github.com/chris-yyau/busdriver/issues/315)) ([8df00f4](https://github.com/chris-yyau/busdriver/commit/8df00f4122c6220db6f2ab8478b911c40f48904c))

## [1.86.1](https://github.com/chris-yyau/busdriver/compare/v1.86.0...v1.86.1) (2026-07-10)


### Bug Fixes

* **security:** fail-closed guard for .github/ changes in scanner detector ([#318](https://github.com/chris-yyau/busdriver/issues/318)) ([834088c](https://github.com/chris-yyau/busdriver/commit/834088cb03278e800d11e986b9c6ad1f90747c0c))

# [1.86.0](https://github.com/chris-yyau/busdriver/compare/v1.85.1...v1.86.0) (2026-07-10)


### Features

* ultimate-tier fable subagent-first + council plugin-root self-resolve ([#317](https://github.com/chris-yyau/busdriver/issues/317)) ([46ba372](https://github.com/chris-yyau/busdriver/commit/46ba37214a702a80eb206ec7335c01e900c8e251))

## [1.85.1](https://github.com/chris-yyau/busdriver/compare/v1.85.0...v1.85.1) (2026-07-10)


### Bug Fixes

* harden bump-version.sh (jq injection, semver anchor, empty-array guard) ([#312](https://github.com/chris-yyau/busdriver/issues/312)) ([a922afe](https://github.com/chris-yyau/busdriver/commit/a922afe18d94184811089275238337f5eb560210))

# [1.85.0](https://github.com/chris-yyau/busdriver/compare/v1.84.7...v1.85.0) (2026-07-10)


### Features

* **rules:** install-exclude mechanism to skip redundant common rules ([#313](https://github.com/chris-yyau/busdriver/issues/313)) ([d4ce47d](https://github.com/chris-yyau/busdriver/commit/d4ce47d71afcb19a702d4ef3f3f29bae27c4641c)), closes [310/#311](https://github.com/chris-yyau/busdriver/issues/311)

## [1.84.7](https://github.com/chris-yyau/busdriver/compare/v1.84.6...v1.84.7) (2026-07-10)


### Reverts

* Revert "refactor: vault 7 upstream-duplicated common rules behind rules-archive ([#310](https://github.com/chris-yyau/busdriver/issues/310))" ([#311](https://github.com/chris-yyau/busdriver/issues/311)) ([1f6e1d9](https://github.com/chris-yyau/busdriver/commit/1f6e1d9f0c5ca2c10886a65ac38d86fd063e6a56))

## [1.84.6](https://github.com/chris-yyau/busdriver/compare/v1.84.5...v1.84.6) (2026-07-09)


### Performance Improvements

* token & hook-latency optimization (registry −3.3k tokens, observe.sh ~571ms→127ms) ([#309](https://github.com/chris-yyau/busdriver/issues/309)) ([913a778](https://github.com/chris-yyau/busdriver/commit/913a778a0b4d743f240e1fada04c025f4794e48c))

## [1.84.5](https://github.com/chris-yyau/busdriver/compare/v1.84.4...v1.84.5) (2026-07-09)


### Bug Fixes

* **upstream:** track 136 vendored skills under 4 new upstreams ([#254](https://github.com/chris-yyau/busdriver/issues/254)) ([#307](https://github.com/chris-yyau/busdriver/issues/307)) ([a3d5fbc](https://github.com/chris-yyau/busdriver/commit/a3d5fbc29f83b775721bd1dda2ef807aecad5507))

## [1.84.4](https://github.com/chris-yyau/busdriver/compare/v1.84.3...v1.84.4) (2026-07-09)


### Bug Fixes

* **pr-grind:** opt-in one-shot Codex nudge when Codex never auto-triggers (none) ([#298](https://github.com/chris-yyau/busdriver/issues/298)) ([#306](https://github.com/chris-yyau/busdriver/issues/306)) ([22b0cbd](https://github.com/chris-yyau/busdriver/commit/22b0cbd6b7f54efaf84efe8a6d77bda196d667a5))

## [1.84.3](https://github.com/chris-yyau/busdriver/compare/v1.84.2...v1.84.3) (2026-07-09)


### Bug Fixes

* **gates:** anchor advisory-downgrade timestamp to github server clock ([#302](https://github.com/chris-yyau/busdriver/issues/302)) ([#305](https://github.com/chris-yyau/busdriver/issues/305)) ([429c4c9](https://github.com/chris-yyau/busdriver/commit/429c4c9030cec15294d904be2e2f4e85462bee0f))

## [1.84.2](https://github.com/chris-yyau/busdriver/compare/v1.84.1...v1.84.2) (2026-07-09)


### Bug Fixes

* **gates:** block indirect-write self-bypass of skip/marker files ([#290](https://github.com/chris-yyau/busdriver/issues/290)) ([#304](https://github.com/chris-yyau/busdriver/issues/304)) ([5045010](https://github.com/chris-yyau/busdriver/commit/504501000a37515514e0869d3a2985f853b6811f))

## [1.84.1](https://github.com/chris-yyau/busdriver/compare/v1.84.0...v1.84.1) (2026-07-08)


### Bug Fixes

* route brainstorming + ultraoracle oracle consults through bash wrapper ([#296](https://github.com/chris-yyau/busdriver/issues/296)) ([#303](https://github.com/chris-yyau/busdriver/issues/303)) ([a4f84bf](https://github.com/chris-yyau/busdriver/commit/a4f84bfab3de53abad2b4a095f5b8e95f67cbae8))

# [1.84.0](https://github.com/chris-yyau/busdriver/compare/v1.83.4...v1.84.0) (2026-07-08)


### Features

* bounded advisory-bot stale-ack timeout downgrade in pr-grind ([#295](https://github.com/chris-yyau/busdriver/issues/295)) ([#300](https://github.com/chris-yyau/busdriver/issues/300)) ([780b2ba](https://github.com/chris-yyau/busdriver/commit/780b2bac08560f7de7376dcf989132629be50da3)), closes [#291](https://github.com/chris-yyau/busdriver/issues/291) [#293](https://github.com/chris-yyau/busdriver/issues/293)

## [1.83.4](https://github.com/chris-yyau/busdriver/compare/v1.83.3...v1.83.4) (2026-07-07)


### Bug Fixes

* run UltraOracle via bash-shebang wrapper so ultra-council works under zsh ([#299](https://github.com/chris-yyau/busdriver/issues/299)) ([9370833](https://github.com/chris-yyau/busdriver/commit/93708335b4dad326f88c4db2d046a4f860201a79)), closes [#6](https://github.com/chris-yyau/busdriver/issues/6)

## [1.83.3](https://github.com/chris-yyau/busdriver/compare/v1.83.2...v1.83.3) (2026-07-07)


### Bug Fixes

* hoist Case 1b rate-limit exemption ahead of Tier E non-success exit ([#294](https://github.com/chris-yyau/busdriver/issues/294)) ([#297](https://github.com/chris-yyau/busdriver/issues/297)) ([a23ca20](https://github.com/chris-yyau/busdriver/commit/a23ca2003a113869a4754887bccd324bc5c4f831))

## [1.83.2](https://github.com/chris-yyau/busdriver/compare/v1.83.1...v1.83.2) (2026-07-07)


### Bug Fixes

* ultra-oracle hideWindow opt-in (visible default) + capture oracle stdout on failure (B8) ([#293](https://github.com/chris-yyau/busdriver/issues/293)) ([8c3414d](https://github.com/chris-yyau/busdriver/commit/8c3414dea4f7f3d63fda4c01b93e2db4a5963b70))

## [1.83.1](https://github.com/chris-yyau/busdriver/compare/v1.83.0...v1.83.1) (2026-07-07)


### Bug Fixes

* downgrade issue-comment rate-limit notices in ack-ledger (Case 1b) ([#292](https://github.com/chris-yyau/busdriver/issues/292)) ([d99001e](https://github.com/chris-yyau/busdriver/commit/d99001eba60db206e434ca9efa99b8d723d074d5))

# [1.83.0](https://github.com/chris-yyau/busdriver/compare/v1.82.0...v1.83.0) (2026-07-07)


### Features

* adopt tranche D upstream vault skills (loop-design-check live + 6 vaulted) ([#291](https://github.com/chris-yyau/busdriver/issues/291)) ([f7e53f8](https://github.com/chris-yyau/busdriver/commit/f7e53f89b130e3d6bf028058a2b60458ee560b8e))

# [1.82.0](https://github.com/chris-yyau/busdriver/compare/v1.81.1...v1.82.0) (2026-07-07)


### Features

* sync verified upstream content across clv2, hooks, and skills ([#289](https://github.com/chris-yyau/busdriver/issues/289)) ([c0d5d16](https://github.com/chris-yyau/busdriver/commit/c0d5d16126e1ec1015731c732283a0e52c06b604)), closes [#2296](https://github.com/chris-yyau/busdriver/issues/2296) [#2300](https://github.com/chris-yyau/busdriver/issues/2300) [#2413](https://github.com/chris-yyau/busdriver/issues/2413) [#2370](https://github.com/chris-yyau/busdriver/issues/2370) [#2417](https://github.com/chris-yyau/busdriver/issues/2417) [#2297](https://github.com/chris-yyau/busdriver/issues/2297) [#276](https://github.com/chris-yyau/busdriver/issues/276)

## [1.81.1](https://github.com/chris-yyau/busdriver/compare/v1.81.0...v1.81.1) (2026-07-06)


### Bug Fixes

* correct upstream attribution and licenses in manifest ([#288](https://github.com/chris-yyau/busdriver/issues/288)) ([7a5a5b8](https://github.com/chris-yyau/busdriver/commit/7a5a5b8cb4160c0b6e168a93a6aa471a5d856829)), closes [hi#end-visual-design](https://github.com/hi/issues/end-visual-design)

# [1.81.0](https://github.com/chris-yyau/busdriver/compare/v1.80.0...v1.81.0) (2026-07-06)


### Features

* complete superpowers v6 adoption (SDD scripts, manifest validator) ([#287](https://github.com/chris-yyau/busdriver/issues/287)) ([1046fbb](https://github.com/chris-yyau/busdriver/commit/1046fbb2d82a6d06459a7fb2eeb8a9a402856fc7)), closes [#49](https://github.com/chris-yyau/busdriver/issues/49) [#147](https://github.com/chris-yyau/busdriver/issues/147) [#215](https://github.com/chris-yyau/busdriver/issues/215)

# [1.80.0](https://github.com/chris-yyau/busdriver/compare/v1.79.3...v1.80.0) (2026-07-06)


### Features

* add vault-promote.sh helper for skill vault promotion ([#285](https://github.com/chris-yyau/busdriver/issues/285)) ([bc3dd76](https://github.com/chris-yyau/busdriver/commit/bc3dd766256b8ae1943a6cfe15bee32a07aeffc8))

## [1.79.3](https://github.com/chris-yyau/busdriver/compare/v1.79.2...v1.79.3) (2026-07-05)


### Bug Fixes

* resolve full-plugin audit findings (gates, agents, commands, CI validators) ([#283](https://github.com/chris-yyau/busdriver/issues/283)) ([b333137](https://github.com/chris-yyau/busdriver/commit/b333137f422c1bb9f5f11fce6abf0e8b2cc04d82))

## [1.79.2](https://github.com/chris-yyau/busdriver/compare/v1.79.1...v1.79.2) (2026-07-05)


### Bug Fixes

* **pr-grind:** reject gitlink path components in excluded-only exclusion verification ([#281](https://github.com/chris-yyau/busdriver/issues/281)) ([#282](https://github.com/chris-yyau/busdriver/issues/282)) ([87df515](https://github.com/chris-yyau/busdriver/commit/87df51574bebeaac6c8186e4d0c12bf34acb6f19))

## [1.79.1](https://github.com/chris-yyau/busdriver/compare/v1.79.0...v1.79.1) (2026-07-05)


### Bug Fixes

* resolve deferred issues [#271](https://github.com/chris-yyau/busdriver/issues/271), [#277](https://github.com/chris-yyau/busdriver/issues/277), [#278](https://github.com/chris-yyau/busdriver/issues/278) ([#280](https://github.com/chris-yyau/busdriver/issues/280)) ([f11b04f](https://github.com/chris-yyau/busdriver/commit/f11b04ffcf577b382a0bd98412b3af343d00a22b)), closes [#252](https://github.com/chris-yyau/busdriver/issues/252)

# [1.79.0](https://github.com/chris-yyau/busdriver/compare/v1.78.0...v1.79.0) (2026-07-04)


### Features

* **skills:** adopt marketing-skills pack into zero-context vault ([#276](https://github.com/chris-yyau/busdriver/issues/276)) ([553aa89](https://github.com/chris-yyau/busdriver/commit/553aa8966ffb9b3f9cb5c36cb7589187960c462f))

# [1.78.0](https://github.com/chris-yyau/busdriver/compare/v1.77.0...v1.78.0) (2026-07-03)


### Features

* **ultimate:** ultimate arbiter rename + ultimate council mythos witness ([#275](https://github.com/chris-yyau/busdriver/issues/275)) ([c9118ef](https://github.com/chris-yyau/busdriver/commit/c9118ef79b9f3c387e91d7d7cf86299497f6455d))

# [1.77.0](https://github.com/chris-yyau/busdriver/compare/v1.76.2...v1.77.0) (2026-07-02)


### Features

* **agents:** tier per-agent reasoning effort with enforced guard ([#272](https://github.com/chris-yyau/busdriver/issues/272)) ([65cd3aa](https://github.com/chris-yyau/busdriver/commit/65cd3aa62dad84bdc23ae45f17c22c43475007d0))

## [1.76.2](https://github.com/chris-yyau/busdriver/compare/v1.76.1...v1.76.2) (2026-07-02)


### Bug Fixes

* **ack-ledger:** branch+SHA-bound check-suite fallback anchor for new-branch codex ack ([#269](https://github.com/chris-yyau/busdriver/issues/269)) ([#270](https://github.com/chris-yyau/busdriver/issues/270)) ([b575734](https://github.com/chris-yyau/busdriver/commit/b57573409eb0c6aaa951c2d9e859bad873ae737f))

## [1.76.1](https://github.com/chris-yyau/busdriver/compare/v1.76.0...v1.76.1) (2026-07-02)


### Bug Fixes

* **refine-notes:** correct tuple unpacking in prune-notes stale loops ([#268](https://github.com/chris-yyau/busdriver/issues/268)) ([9d5024c](https://github.com/chris-yyau/busdriver/commit/9d5024c63606e8bccea8e7e83edd4d2c5fd63a44))

# [1.76.0](https://github.com/chris-yyau/busdriver/compare/v1.75.0...v1.76.0) (2026-07-01)


### Features

* **blueprint-review:** enforce ultra-arbiter opt-in + CI/test hardening ([#265](https://github.com/chris-yyau/busdriver/issues/265)) ([#267](https://github.com/chris-yyau/busdriver/issues/267)) ([fb86e2f](https://github.com/chris-yyau/busdriver/commit/fb86e2f01b3ef5e58f322bda9e74aa069d254564)), closes [#266](https://github.com/chris-yyau/busdriver/issues/266)

# [1.75.0](https://github.com/chris-yyau/busdriver/compare/v1.74.0...v1.75.0) (2026-07-01)


### Features

* **blueprint-review:** opus-default arbiter, drop fable, gateway-fable as opt-in ultra arbiter ([#266](https://github.com/chris-yyau/busdriver/issues/266)) ([cd320a1](https://github.com/chris-yyau/busdriver/commit/cd320a16c22271cc2dc00b153987becf6215e2b3)), closes [#265](https://github.com/chris-yyau/busdriver/issues/265)

# [1.74.0](https://github.com/chris-yyau/busdriver/compare/v1.73.0...v1.74.0) (2026-07-01)


### Features

* **ultraoracle:** ADR 0007 Phase 5 — two-round retrieval loop (deterministic core) ([#263](https://github.com/chris-yyau/busdriver/issues/263)) ([4de5dc1](https://github.com/chris-yyau/busdriver/commit/4de5dc1a2f5984614335df0207204c8ac54d7118))

# [1.73.0](https://github.com/chris-yyau/busdriver/compare/v1.72.2...v1.73.0) (2026-06-30)


### Features

* **ultra-council:** render UltraOracle as separate expert witness (ADR 0007 phase 3) ([#261](https://github.com/chris-yyau/busdriver/issues/261)) ([0c2f157](https://github.com/chris-yyau/busdriver/commit/0c2f1578cf0bfcab4f682a55509e47e32b9be434))

## [1.72.2](https://github.com/chris-yyau/busdriver/compare/v1.72.1...v1.72.2) (2026-06-29)


### Bug Fixes

* **test:** eliminate SIGPIPE race in verdict-freshness cleanup check ([#260](https://github.com/chris-yyau/busdriver/issues/260)) ([b1a9bd4](https://github.com/chris-yyau/busdriver/commit/b1a9bd45f99e8db9722b915b5af801b7f789838f))

## [1.72.1](https://github.com/chris-yyau/busdriver/compare/v1.72.0...v1.72.1) (2026-06-29)


### Bug Fixes

* **ultra-oracle:** reject degenerate near-empty verdicts (false-ok) ([#259](https://github.com/chris-yyau/busdriver/issues/259)) ([ca7e1c3](https://github.com/chris-yyau/busdriver/commit/ca7e1c381a8c495607c3648c6b3f60a4dcd7b993))

# [1.72.0](https://github.com/chris-yyau/busdriver/compare/v1.71.5...v1.72.0) (2026-06-28)


### Features

* **ultraoracle:** ADR 0007 Phase 1 — standalone expert-witness skill ([#258](https://github.com/chris-yyau/busdriver/issues/258)) ([194d735](https://github.com/chris-yyau/busdriver/commit/194d73575985093d6633514f6e74c5f3ec5dfb4e)), closes [#2](https://github.com/chris-yyau/busdriver/issues/2)

## [1.71.5](https://github.com/chris-yyau/busdriver/compare/v1.71.4...v1.71.5) (2026-06-28)


### Bug Fixes

* **ui-ux-pro-max:** path containment + input validation ([#234](https://github.com/chris-yyau/busdriver/issues/234)) ([#256](https://github.com/chris-yyau/busdriver/issues/256)) ([a6bb638](https://github.com/chris-yyau/busdriver/commit/a6bb6380e565f91d3a1cb4a8163f9f74295d9871))

## [1.71.4](https://github.com/chris-yyau/busdriver/compare/v1.71.3...v1.71.4) (2026-06-27)


### Bug Fixes

* **security:** harden upstream-synced path-safety + validate-hooks escaping ([#249](https://github.com/chris-yyau/busdriver/issues/249)) ([b2dc23a](https://github.com/chris-yyau/busdriver/commit/b2dc23a805ea34a7969a7a531d5a10de0cad3ca2))

## [1.71.3](https://github.com/chris-yyau/busdriver/compare/v1.71.2...v1.71.3) (2026-06-27)


### Bug Fixes

* **skills:** correct vendored ui-ux/supabase doc refs and track upstreams ([#255](https://github.com/chris-yyau/busdriver/issues/255)) ([30be5d9](https://github.com/chris-yyau/busdriver/commit/30be5d9ac4689a1b8e753111b1cc1b0f4814c1bc)), closes [#254](https://github.com/chris-yyau/busdriver/issues/254)

## [1.71.2](https://github.com/chris-yyau/busdriver/compare/v1.71.1...v1.71.2) (2026-06-27)


### Bug Fixes

* **litmus:** refuse excluded-only auto-pass when PR modifies review-exclude ([#252](https://github.com/chris-yyau/busdriver/issues/252)) ([#253](https://github.com/chris-yyau/busdriver/issues/253)) ([2e2aca4](https://github.com/chris-yyau/busdriver/commit/2e2aca444acf9bb5f7e022977df0998f7fcc0cd0))

## [1.71.1](https://github.com/chris-yyau/busdriver/compare/v1.71.0...v1.71.1) (2026-06-27)


### Bug Fixes

* **litmus:** unblock excluded-only PRs via PASS-EXCLUDED marker ([#250](https://github.com/chris-yyau/busdriver/issues/250)) ([72941bf](https://github.com/chris-yyau/busdriver/commit/72941bfe8283f3b50e314ba3edf54dbb32787dd3)), closes [#226](https://github.com/chris-yyau/busdriver/issues/226)

# [1.71.0](https://github.com/chris-yyau/busdriver/compare/v1.70.1...v1.71.0) (2026-06-25)


### Features

* adopt upstream gap-filler skills, agents, and rules from ECC ([#240](https://github.com/chris-yyau/busdriver/issues/240)) ([8b244e4](https://github.com/chris-yyau/busdriver/commit/8b244e4f18abd2b40b84b7b2b2bf32b94bfc9e17)), closes [#239](https://github.com/chris-yyau/busdriver/issues/239) [hi#score](https://github.com/hi/issues/score) [hi#score](https://github.com/hi/issues/score) [hi#score-example](https://github.com/hi/issues/score-example) [hi#score-example](https://github.com/hi/issues/score-example)

## [1.70.1](https://github.com/chris-yyau/busdriver/compare/v1.70.0...v1.70.1) (2026-06-23)


### Bug Fixes

* clear stale ultra-oracle output before dispatch ([#243](https://github.com/chris-yyau/busdriver/issues/243)) ([b36764a](https://github.com/chris-yyau/busdriver/commit/b36764ab182c9b7a0318e478895a96d87d833453))

# [1.70.0](https://github.com/chris-yyau/busdriver/compare/v1.69.0...v1.70.0) (2026-06-23)


### Features

* register devin as a fourth pr-grind ack-panel reviewer ([#241](https://github.com/chris-yyau/busdriver/issues/241)) ([209317f](https://github.com/chris-yyau/busdriver/commit/209317fa0ea1e151ade3cd9fffcb4aabb69c05dd))

# [1.69.0](https://github.com/chris-yyau/busdriver/compare/v1.68.0...v1.69.0) (2026-06-22)


### Features

* add opt-in oracle-max (GPT-5.5 Pro) consult at three surfaces ([#237](https://github.com/chris-yyau/busdriver/issues/237)) ([b0bef95](https://github.com/chris-yyau/busdriver/commit/b0bef957351e9450276431a71b154e3bdfc2a946))

# [1.68.0](https://github.com/chris-yyau/busdriver/compare/v1.67.0...v1.68.0) (2026-06-22)


### Features

* retry external review CLIs before droid fallback (blueprint, council, litmus) ([#236](https://github.com/chris-yyau/busdriver/issues/236)) ([a50e6d3](https://github.com/chris-yyau/busdriver/commit/a50e6d3f8a0d8ed8734c809abad031949e00daa8))

# [1.67.0](https://github.com/chris-yyau/busdriver/compare/v1.66.1...v1.67.0) (2026-06-21)


### Features

* **skills:** vendor ui-ux-pro-max + supabase-postgres-best-practices into busdriver ([#233](https://github.com/chris-yyau/busdriver/issues/233)) ([349e9c0](https://github.com/chris-yyau/busdriver/commit/349e9c0ebc2dec3218cbd1e6186d97f5c00cdeae))

## [1.66.1](https://github.com/chris-yyau/busdriver/compare/v1.66.0...v1.66.1) (2026-06-21)


### Bug Fixes

* state-dir-aware absolute skip-file paths + firecrawl allow-list helpers ([#232](https://github.com/chris-yyau/busdriver/issues/232)) ([9331840](https://github.com/chris-yyau/busdriver/commit/9331840eacc97fc0f34ad50bb0da02d331af17df)), closes [#228](https://github.com/chris-yyau/busdriver/issues/228)

# [1.66.0](https://github.com/chris-yyau/busdriver/compare/v1.65.0...v1.66.0) (2026-06-21)


### Features

* **skills:** consolidate web/docs/design/native tooling into busdriver; adopt official Vercel/Exa/Context7; rewrite deep-research ([#228](https://github.com/chris-yyau/busdriver/issues/228)) ([a822f91](https://github.com/chris-yyau/busdriver/commit/a822f91444ce70a1c7ed682521cef77dbacf7888))

# [1.65.0](https://github.com/chris-yyau/busdriver/compare/v1.64.0...v1.65.0) (2026-06-21)


### Features

* hand litmus PR-mode deep review to Codex lead + read-only Opus backstop ([#225](https://github.com/chris-yyau/busdriver/issues/225)) ([25ebef8](https://github.com/chris-yyau/busdriver/commit/25ebef878190b18d8cbbc7b676e47cffd87a4d34))

# [1.64.0](https://github.com/chris-yyau/busdriver/compare/v1.63.1...v1.64.0) (2026-06-20)


### Features

* auto-re-trigger codex when it is the sole stale blocker on an unchanged HEAD ([#221](https://github.com/chris-yyau/busdriver/issues/221)) ([c2462a6](https://github.com/chris-yyau/busdriver/commit/c2462a6d60ae69c1c2105f87257e91702085fb89)), closes [#stubbed](https://github.com/chris-yyau/busdriver/issues/stubbed)

## [1.63.1](https://github.com/chris-yyau/busdriver/compare/v1.63.0...v1.63.1) (2026-06-20)


### Bug Fixes

* **pr-grind:** carry reviewer acks forward across content-identical force-pushes ([#217](https://github.com/chris-yyau/busdriver/issues/217)) ([a900bf6](https://github.com/chris-yyau/busdriver/commit/a900bf6138d161fa6c55b2c23dc5f1673a334f90)), closes [186/#189](https://github.com/chris-yyau/busdriver/issues/189)

# [1.63.0](https://github.com/chris-yyau/busdriver/compare/v1.62.6...v1.63.0) (2026-06-20)


### Features

* opencode harness support — litmus, blueprint-review, council, pr-grind ([#207](https://github.com/chris-yyau/busdriver/issues/207)) ([ff1d0a3](https://github.com/chris-yyau/busdriver/commit/ff1d0a3b9cc29a497b7d7abfa9480bf6aa8ec537))


### Reverts

* remove opencode install docs from main README ([#213](https://github.com/chris-yyau/busdriver/issues/213) throwaway) ([#214](https://github.com/chris-yyau/busdriver/issues/214)) ([6869ba0](https://github.com/chris-yyau/busdriver/commit/6869ba02fa439782898335a5e4ae4086397b130a)), closes [#207](https://github.com/chris-yyau/busdriver/issues/207) [#207](https://github.com/chris-yyau/busdriver/issues/207)

## [1.62.6](https://github.com/chris-yyau/busdriver/compare/v1.62.5...v1.62.6) (2026-06-19)


### Bug Fixes

* **security-ci:** run secret scanning unconditionally on every PR ([#211](https://github.com/chris-yyau/busdriver/issues/211)) ([a18c7d0](https://github.com/chris-yyau/busdriver/commit/a18c7d0228b0a05a1306e1938b114dae78fff7b6)), closes [#172](https://github.com/chris-yyau/busdriver/issues/172) [#209](https://github.com/chris-yyau/busdriver/issues/209) [#209](https://github.com/chris-yyau/busdriver/issues/209) [#209](https://github.com/chris-yyau/busdriver/issues/209)

## [1.62.5](https://github.com/chris-yyau/busdriver/compare/v1.62.4...v1.62.5) (2026-06-18)


### Bug Fixes

* **ack-ledger:** fail closed on Tier-F +1 when push anchor absent ([#189](https://github.com/chris-yyau/busdriver/issues/189)) ([#205](https://github.com/chris-yyau/busdriver/issues/205)) ([61c20f2](https://github.com/chris-yyau/busdriver/commit/61c20f20844e0c179894594f1fff8dfad0b57544))

## [1.62.4](https://github.com/chris-yyau/busdriver/compare/v1.62.3...v1.62.4) (2026-06-17)


### Bug Fixes

* **ack-ledger:** push-anchor resolved-Codex-thread ack, fail closed without push date ([#186](https://github.com/chris-yyau/busdriver/issues/186), [#187](https://github.com/chris-yyau/busdriver/issues/187)) ([#204](https://github.com/chris-yyau/busdriver/issues/204)) ([41d109d](https://github.com/chris-yyau/busdriver/commit/41d109dd85edb27a2bb49c7bb7c37c5d48a3a56b))

## [1.62.3](https://github.com/chris-yyau/busdriver/compare/v1.62.2...v1.62.3) (2026-06-16)


### Bug Fixes

* **blueprint-review:** neutralize inherited Edit allow rules in gateway arbiter ([#198](https://github.com/chris-yyau/busdriver/issues/198)) ([#201](https://github.com/chris-yyau/busdriver/issues/201)) ([5f3c9f8](https://github.com/chris-yyau/busdriver/commit/5f3c9f8baf9a0d333fa463901dfda9547e4337f8)), closes [#202](https://github.com/chris-yyau/busdriver/issues/202)

## [1.62.2](https://github.com/chris-yyau/busdriver/compare/v1.62.1...v1.62.2) (2026-06-16)


### Bug Fixes

* **gates:** cwd-anchor repo resolution to close cd-substitution fail-open ([#200](https://github.com/chris-yyau/busdriver/issues/200)) ([16a5962](https://github.com/chris-yyau/busdriver/commit/16a5962da39fb9edb1482332acb7b8ef511aff81))

## [1.62.1](https://github.com/chris-yyau/busdriver/compare/v1.62.0...v1.62.1) (2026-06-14)


### Bug Fixes

* **blueprint-review:** make gateway arbiter work live + harden credential containment ([#197](https://github.com/chris-yyau/busdriver/issues/197)) ([649b310](https://github.com/chris-yyau/busdriver/commit/649b310bba1946d80aa9c402fb86eef87fefca78))

# [1.62.0](https://github.com/chris-yyau/busdriver/compare/v1.61.1...v1.62.0) (2026-06-12)


### Features

* **blueprint-review:** add gateway-fable arbiter fallback rung ([#196](https://github.com/chris-yyau/busdriver/issues/196)) ([96c9359](https://github.com/chris-yyau/busdriver/commit/96c93595214e5ea25d70b552a4c6be779db6e918))

## [1.61.1](https://github.com/chris-yyau/busdriver/compare/v1.61.0...v1.61.1) (2026-06-11)


### Bug Fixes

* **pre-pr-gate:** defer PR marker consumption until gh pr create succeeds ([#194](https://github.com/chris-yyau/busdriver/issues/194)) ([19aac01](https://github.com/chris-yyau/busdriver/commit/19aac01a7701bf0fe6293236c82883dd65ce73a6))

# [1.61.0](https://github.com/chris-yyau/busdriver/compare/v1.60.0...v1.61.0) (2026-06-10)


### Features

* **blueprint-review:** explicit arbiter model fallback chain (fable -> opus -> inherit) ([#193](https://github.com/chris-yyau/busdriver/issues/193)) ([6a4f43a](https://github.com/chris-yyau/busdriver/commit/6a4f43a750cceb80785a2692d2c0f468bc4cd5cd))

# [1.60.0](https://github.com/chris-yyau/busdriver/compare/v1.59.0...v1.60.0) (2026-06-10)


### Features

* **blueprint-review:** fresh fable subagent arbiter + verdict freshness re-key (adr 0003) ([#191](https://github.com/chris-yyau/busdriver/issues/191)) ([4568192](https://github.com/chris-yyau/busdriver/commit/45681923899a7ec1e25abad22e783a3ef562ae40))

# [1.59.0](https://github.com/chris-yyau/busdriver/compare/v1.58.0...v1.59.0) (2026-06-07)


### Features

* **orchestrator:** adopt impeccable + taste-skill dual-engine for ui/ux routing ([#190](https://github.com/chris-yyau/busdriver/issues/190)) ([b678351](https://github.com/chris-yyau/busdriver/commit/b678351a8f150c2b4584093d6f5fc0e43156948d)), closes [minimalist/brutalist/hi#end](https://github.com/minimalist/brutalist/hi/issues/end)

# [1.58.0](https://github.com/chris-yyau/busdriver/compare/v1.57.0...v1.58.0) (2026-06-07)


### Features

* **pr-grind:** gate Codex review via reaction-aware ack-ledger Tier F ([#185](https://github.com/chris-yyau/busdriver/issues/185)) ([81ea25a](https://github.com/chris-yyau/busdriver/commit/81ea25a3e4c330d11bf3a38ab4831c747ffa224a)), closes [#142](https://github.com/chris-yyau/busdriver/issues/142) [#140](https://github.com/chris-yyau/busdriver/issues/140) [#mock](https://github.com/chris-yyau/busdriver/issues/mock)

# [1.57.0](https://github.com/chris-yyau/busdriver/compare/v1.56.2...v1.57.0) (2026-06-06)


### Features

* harness epistemic-honesty (verify reflex + coverage provenance + council settling-checks) ([#184](https://github.com/chris-yyau/busdriver/issues/184)) ([4b8ad29](https://github.com/chris-yyau/busdriver/commit/4b8ad29f62c92361cd4a27d152b776803f9a07a0))

## [1.56.2](https://github.com/chris-yyau/busdriver/compare/v1.56.1...v1.56.2) (2026-06-06)


### Bug Fixes

* **litmus:** guard smart-context against large/long-line diff hang ([#183](https://github.com/chris-yyau/busdriver/issues/183)) ([7e86ed4](https://github.com/chris-yyau/busdriver/commit/7e86ed48a4f4758e41731d3fd9fd9471050cdac9))

## [1.56.1](https://github.com/chris-yyau/busdriver/compare/v1.56.0...v1.56.1) (2026-06-05)


### Bug Fixes

* **pr-grind:** approver-gap detector reads classic branch protection too ([#182](https://github.com/chris-yyau/busdriver/issues/182)) ([9e510d7](https://github.com/chris-yyau/busdriver/commit/9e510d7df56e30cdbb7509092e0101765869548e))

# [1.56.0](https://github.com/chris-yyau/busdriver/compare/v1.55.0...v1.56.0) (2026-06-05)


### Features

* **ci:** adopt canonical no-dedup bypass-audit standard ([#181](https://github.com/chris-yyau/busdriver/issues/181)) ([ba03bec](https://github.com/chris-yyau/busdriver/commit/ba03becff3c34130bdd24b5cc2a7d9bb8404ceac))

# [1.55.0](https://github.com/chris-yyau/busdriver/compare/v1.54.6...v1.55.0) (2026-06-05)


### Features

* **pr-grind:** swap greptile to cursor in ack registry, add codex as collected reviewer ([#179](https://github.com/chris-yyau/busdriver/issues/179)) ([639654c](https://github.com/chris-yyau/busdriver/commit/639654c5083a2dfac691daf395886175f54c7d6e))

## [1.54.6](https://github.com/chris-yyau/busdriver/compare/v1.54.5...v1.54.6) (2026-06-04)


### Bug Fixes

* **ci:** dedup admin-bypass audit issues by commit sha ([#177](https://github.com/chris-yyau/busdriver/issues/177)) ([868b5f2](https://github.com/chris-yyau/busdriver/commit/868b5f27c6666c4fb288373be6f60e984bd46459)), closes [Dive-And-Dev/diveanddev.com#30](https://github.com/Dive-And-Dev/diveanddev.com/issues/30)

## [1.54.5](https://github.com/chris-yyau/busdriver/compare/v1.54.4...v1.54.5) (2026-06-03)


### Bug Fixes

* **pr-grind:** unify check-status filter via shared relevant-check-status.sh ([#173](https://github.com/chris-yyau/busdriver/issues/173)) ([59425bb](https://github.com/chris-yyau/busdriver/commit/59425bb9d69f88a8446f142bda56709ef412dd8c)), closes [#155](https://github.com/chris-yyau/busdriver/issues/155) [#154](https://github.com/chris-yyau/busdriver/issues/154)

## [1.54.4](https://github.com/chris-yyau/busdriver/compare/v1.54.3...v1.54.4) (2026-06-01)


### Bug Fixes

* **security:** resolve codeql code-scanning alerts (double-escape, dom-xss, incomplete-escape) ([#169](https://github.com/chris-yyau/busdriver/issues/169)) ([6d8ff9f](https://github.com/chris-yyau/busdriver/commit/6d8ff9ff141a7f2720acebcef9f5d6dee9dce0aa)), closes [js/xss-throu#dom](https://github.com/js/xss-throu/issues/dom)

## [1.54.3](https://github.com/chris-yyau/busdriver/compare/v1.54.2...v1.54.3) (2026-05-29)


### Bug Fixes

* **codex-goal:** resolve plugin scripts via CLAUDE_PLUGIN_ROOT in consumer repos ([#168](https://github.com/chris-yyau/busdriver/issues/168)) ([6dc09b1](https://github.com/chris-yyau/busdriver/commit/6dc09b1e94ce9576906a156fe6a5ed2ca2f189f1))

## [1.54.2](https://github.com/chris-yyau/busdriver/compare/v1.54.1...v1.54.2) (2026-05-29)


### Bug Fixes

* **litmus:** point forge-block at trusted writer + cap cosmetic pr findings ([#167](https://github.com/chris-yyau/busdriver/issues/167)) ([dafabc9](https://github.com/chris-yyau/busdriver/commit/dafabc9dc2f12eebf50bcaa813075ded2694e4c5))

## [1.54.1](https://github.com/chris-yyau/busdriver/compare/v1.54.0...v1.54.1) (2026-05-29)


### Performance Improvements

* reduce per-session context via progressive disclosure ([#165](https://github.com/chris-yyau/busdriver/issues/165)) ([abefb75](https://github.com/chris-yyau/busdriver/commit/abefb759f25886cc3d8175f7de22428931eecb4b)), closes [#3542](https://github.com/chris-yyau/busdriver/issues/3542)

# [1.54.0](https://github.com/chris-yyau/busdriver/compare/v1.53.3...v1.54.0) (2026-05-29)


### Features

* add runtime droid fallback for failed council and blueprint voices ([#164](https://github.com/chris-yyau/busdriver/issues/164)) ([f617127](https://github.com/chris-yyau/busdriver/commit/f617127a3547dca737759d28c6d7ac6c04f80f7d))

## [1.53.3](https://github.com/chris-yyau/busdriver/compare/v1.53.2...v1.53.3) (2026-05-28)


### Bug Fixes

* **litmus:** bypass codex-companion stdin EAGAIN via --prompt-file ([#162](https://github.com/chris-yyau/busdriver/issues/162)) ([2484aa6](https://github.com/chris-yyau/busdriver/commit/2484aa63703b2b373591a2c677024b3c2bca7c3a))

## [1.53.2](https://github.com/chris-yyau/busdriver/compare/v1.53.1...v1.53.2) (2026-05-27)


### Bug Fixes

* **ack-ledger:** add tier e for legacy commit-statuses api (coderabbit free-tier) ([#161](https://github.com/chris-yyau/busdriver/issues/161)) ([4a7cc8d](https://github.com/chris-yyau/busdriver/commit/4a7cc8d10280f8e9c65eb83da817e027d257a7c2)), closes [HI#confidence](https://github.com/HI/issues/confidence)

## [1.53.1](https://github.com/chris-yyau/busdriver/compare/v1.53.0...v1.53.1) (2026-05-27)


### Bug Fixes

* **litmus:** bump codex retry defaults to absorb rate-limit windows ([#160](https://github.com/chris-yyau/busdriver/issues/160)) ([6c2b9f0](https://github.com/chris-yyau/busdriver/commit/6c2b9f0d09cb3740a5dfd5036f36a4d6991ff500))

# [1.53.0](https://github.com/chris-yyau/busdriver/compare/v1.52.0...v1.53.0) (2026-05-27)


### Features

* **grill-me:** keyword-triggered re-ask of self-decided reversible picks ([#158](https://github.com/chris-yyau/busdriver/issues/158)) ([55465d2](https://github.com/chris-yyau/busdriver/commit/55465d2a17d36bb88516d9a4ae7b49bb1bc0be4a)), closes [#157](https://github.com/chris-yyau/busdriver/issues/157)

# [1.52.0](https://github.com/chris-yyau/busdriver/compare/v1.51.1...v1.52.0) (2026-05-27)


### Features

* **spec-protocol:** classify-before-asking in brainstorming + grill-me ([#156](https://github.com/chris-yyau/busdriver/issues/156)) ([2a3a30e](https://github.com/chris-yyau/busdriver/commit/2a3a30e3567c06c58f8c6225eab9a42c886c1836))

## [1.51.1](https://github.com/chris-yyau/busdriver/compare/v1.51.0...v1.51.1) (2026-05-27)


### Bug Fixes

* **pre-merge-gate:** only block on failures of required checks ([#155](https://github.com/chris-yyau/busdriver/issues/155)) ([19ff9e2](https://github.com/chris-yyau/busdriver/commit/19ff9e26ceae60a321a159541e5712107196210a)), closes [#154](https://github.com/chris-yyau/busdriver/issues/154)

# [1.51.0](https://github.com/chris-yyau/busdriver/compare/v1.50.0...v1.51.0) (2026-05-26)


### Features

* **research:** tavily+exa primary, reserve firecrawl as paid fallback ([#153](https://github.com/chris-yyau/busdriver/issues/153)) ([8b4411e](https://github.com/chris-yyau/busdriver/commit/8b4411ec53cc6229045a3f80449ec7441280df80))

# [1.50.0](https://github.com/chris-yyau/busdriver/compare/v1.49.1...v1.50.0) (2026-05-26)


### Features

* **grok:** add as 3rd external voice in council and blueprint-review ([#152](https://github.com/chris-yyau/busdriver/issues/152)) ([f0b1fce](https://github.com/chris-yyau/busdriver/commit/f0b1fcee4d7d61a73017a544fb80deb8b4f773a1))

## [1.49.1](https://github.com/chris-yyau/busdriver/compare/v1.49.0...v1.49.1) (2026-05-25)


### Bug Fixes

* **scorecard:** remove top-level defaults block to unblock publish ([#151](https://github.com/chris-yyau/busdriver/issues/151)) ([a51328d](https://github.com/chris-yyau/busdriver/commit/a51328dbe05e248784c7d6d504798c5308d12122)), closes [#45](https://github.com/chris-yyau/busdriver/issues/45)

# [1.49.0](https://github.com/chris-yyau/busdriver/compare/v1.48.0...v1.49.0) (2026-05-24)


### Features

* **blueprint-review:** medium-trajectory early-stop + raise max_iter 3→5 ([#149](https://github.com/chris-yyau/busdriver/issues/149)) ([2513579](https://github.com/chris-yyau/busdriver/commit/25135799c664eda7f7ad3c968a93b0a7dd9dbd70)), closes [HI#only](https://github.com/HI/issues/only) [#55](https://github.com/chris-yyau/busdriver/issues/55)

# [1.48.0](https://github.com/chris-yyau/busdriver/compare/v1.47.0...v1.48.0) (2026-05-24)


### Features

* add package provenance audit to security-reviewer ([#148](https://github.com/chris-yyau/busdriver/issues/148)) ([a7ad7b6](https://github.com/chris-yyau/busdriver/commit/a7ad7b67d5e8f706046aa1fad1999fef6aa94871))

# [1.47.0](https://github.com/chris-yyau/busdriver/compare/v1.46.0...v1.47.0) (2026-05-23)


### Features

* **skills:** auto-route to codex on stalls + verifier-shaped plans ([#143](https://github.com/chris-yyau/busdriver/issues/143)) ([2082d0d](https://github.com/chris-yyau/busdriver/commit/2082d0d12506981802bc459862e5dcc8ae2317cc))

# [1.46.0](https://github.com/chris-yyau/busdriver/compare/v1.45.0...v1.46.0) (2026-05-23)


### Features

* **pr-grind:** solo-admin auto-detect for implicit --admin-on-approver-gap ([#142](https://github.com/chris-yyau/busdriver/issues/142)) ([db23f71](https://github.com/chris-yyau/busdriver/commit/db23f716033d070df1e235743481b9f8a8e0388e)), closes [HI#severity](https://github.com/HI/issues/severity)

# [1.45.0](https://github.com/chris-yyau/busdriver/compare/v1.44.0...v1.45.0) (2026-05-22)


### Features

* **litmus:** escalate to droid before builtin on codex rate-limit ([#141](https://github.com/chris-yyau/busdriver/issues/141)) ([586364e](https://github.com/chris-yyau/busdriver/commit/586364ef9a264ba127c6892cb81962e42130d959)), closes [#97](https://github.com/chris-yyau/busdriver/issues/97)

# [1.44.0](https://github.com/chris-yyau/busdriver/compare/v1.43.2...v1.44.0) (2026-05-22)


### Features

* **ack-ledger:** self-resolver re-execs working-tree copy from busdriver source repo ([#140](https://github.com/chris-yyau/busdriver/issues/140)) ([b6780a3](https://github.com/chris-yyau/busdriver/commit/b6780a37dc57fef8a9669c948f9038db9280374b))

## [1.43.2](https://github.com/chris-yyau/busdriver/compare/v1.43.1...v1.43.2) (2026-05-22)


### Bug Fixes

* **ack-ledger:** relax case 3 body regex to substring match ([#138](https://github.com/chris-yyau/busdriver/issues/138)) ([#139](https://github.com/chris-yyau/busdriver/issues/139)) ([ad18ad8](https://github.com/chris-yyau/busdriver/commit/ad18ad8188a792708d197b512239676b60ec2d92)), closes [#137](https://github.com/chris-yyau/busdriver/issues/137)

## [1.43.1](https://github.com/chris-yyau/busdriver/compare/v1.43.0...v1.43.1) (2026-05-22)


### Performance Improvements

* **codex-goal-dispatch:** replace O(N×M) linear scan with awk join ([#133](https://github.com/chris-yyau/busdriver/issues/133)) ([#137](https://github.com/chris-yyau/busdriver/issues/137)) ([62e1706](https://github.com/chris-yyau/busdriver/commit/62e170605faf7b33211e7053e09776dde623b2cd)), closes [#131](https://github.com/chris-yyau/busdriver/issues/131)

# [1.43.0](https://github.com/chris-yyau/busdriver/compare/v1.42.0...v1.43.0) (2026-05-21)


### Features

* **council:** droid fallback + strip opencode/amp/claude/aider CLI surface ([#134](https://github.com/chris-yyau/busdriver/issues/134)) ([41d31ef](https://github.com/chris-yyau/busdriver/commit/41d31ef0686e809f2b6443251ba04efd9435a0e4))

# [1.42.0](https://github.com/chris-yyau/busdriver/compare/v1.41.6...v1.42.0) (2026-05-21)


### Features

* **ack-ledger:** case 3 for check-run conclusion=skipped on head ([#130](https://github.com/chris-yyau/busdriver/issues/130)) ([952ad95](https://github.com/chris-yyau/busdriver/commit/952ad95295ec15885e5de4574d654b87a608fd06))

## [1.41.6](https://github.com/chris-yyau/busdriver/compare/v1.41.5...v1.41.6) (2026-05-21)


### Bug Fixes

* **codex-goal-handover:** dispatcher commits, not codex ([#131](https://github.com/chris-yyau/busdriver/issues/131)) ([ddd370a](https://github.com/chris-yyau/busdriver/commit/ddd370aaad21f0fde3087643dfd56425b9bc5b8e))

## [1.41.5](https://github.com/chris-yyau/busdriver/compare/v1.41.4...v1.41.5) (2026-05-20)


### Bug Fixes

* **pr-grind:** bail Step 0 when baseRefName not in {main,master,develop} ([#127](https://github.com/chris-yyau/busdriver/issues/127)) ([a093505](https://github.com/chris-yyau/busdriver/commit/a0935058308ab536053a0f8d9fbad7f661058567)), closes [#122](https://github.com/chris-yyau/busdriver/issues/122) [HI#severity](https://github.com/HI/issues/severity)

## [1.41.4](https://github.com/chris-yyau/busdriver/compare/v1.41.3...v1.41.4) (2026-05-20)


### Bug Fixes

* **pre-merge-gate:** per-PR marker check + deferred bypass consumption ([#117](https://github.com/chris-yyau/busdriver/issues/117)) ([216ef19](https://github.com/chris-yyau/busdriver/commit/216ef193fa3253253b9b1891401054a94e77b825)), closes [HI#confidence](https://github.com/HI/issues/confidence) [#pr-merge](https://github.com/chris-yyau/busdriver/issues/pr-merge) [HI#severity](https://github.com/HI/issues/severity) [HI#confidence](https://github.com/HI/issues/confidence) [#pr-merge](https://github.com/chris-yyau/busdriver/issues/pr-merge)

## [1.41.3](https://github.com/chris-yyau/busdriver/compare/v1.41.2...v1.41.3) (2026-05-19)


### Bug Fixes

* **pr-grind:** commitlint pre-flight before commit (closes [#114](https://github.com/chris-yyau/busdriver/issues/114)) ([#115](https://github.com/chris-yyau/busdriver/issues/115)) ([dc4eaa7](https://github.com/chris-yyau/busdriver/commit/dc4eaa72af1c369204f917b31c4a69f92ce03c27)), closes [#113](https://github.com/chris-yyau/busdriver/issues/113)

## [1.41.2](https://github.com/chris-yyau/busdriver/compare/v1.41.1...v1.41.2) (2026-05-19)


### Bug Fixes

* **dispatch-cli:** default council/dispatch droid tier to high ([#116](https://github.com/chris-yyau/busdriver/issues/116)) ([656ed36](https://github.com/chris-yyau/busdriver/commit/656ed36578f4532069833930261cba78ec2d2c66)), closes [#97](https://github.com/chris-yyau/busdriver/issues/97) [#97](https://github.com/chris-yyau/busdriver/issues/97)

## [1.41.1](https://github.com/chris-yyau/busdriver/compare/v1.41.0...v1.41.1) (2026-05-18)


### Bug Fixes

* **ack-ledger:** downgrade one-and-done COMMENTED bot to none ([#112](https://github.com/chris-yyau/busdriver/issues/112)) ([7499091](https://github.com/chris-yyau/busdriver/commit/7499091aca6e2a1e0888d811db33907dfb8620c4))

# [1.41.0](https://github.com/chris-yyau/busdriver/compare/v1.40.2...v1.41.0) (2026-05-18)


### Features

* **pr-grind:** commit-ownership inversion — Phase 2-6 + routing fix ([#111](https://github.com/chris-yyau/busdriver/issues/111)) ([153bb6b](https://github.com/chris-yyau/busdriver/commit/153bb6bfcac23fc1bf2dd38a24c4aee594e5bca2)), closes [#4](https://github.com/chris-yyau/busdriver/issues/4) [#1](https://github.com/chris-yyau/busdriver/issues/1) [#2](https://github.com/chris-yyau/busdriver/issues/2)

## [1.40.2](https://github.com/chris-yyau/busdriver/compare/v1.40.1...v1.40.2) (2026-05-17)


### Bug Fixes

* **pr-grind:** merge-cleanup drift-resistance + branch-currency detection ([#107](https://github.com/chris-yyau/busdriver/issues/107)) ([8fb39e7](https://github.com/chris-yyau/busdriver/commit/8fb39e7963d8b5e2ce8e89c0f25e0d8f1f6a7213)), closes [#102](https://github.com/chris-yyau/busdriver/issues/102) [#98](https://github.com/chris-yyau/busdriver/issues/98) [#102](https://github.com/chris-yyau/busdriver/issues/102) [#103](https://github.com/chris-yyau/busdriver/issues/103)

## [1.40.1](https://github.com/chris-yyau/busdriver/compare/v1.40.0...v1.40.1) (2026-05-17)


### Bug Fixes

* **codex-goal-handover:** allow git writes in sandbox + document litmus bypass ([#106](https://github.com/chris-yyau/busdriver/issues/106)) ([67ae05c](https://github.com/chris-yyau/busdriver/commit/67ae05cca1675b3b256f8eaff1cdd5cc026dc679)), closes [#108](https://github.com/chris-yyau/busdriver/issues/108) [#108](https://github.com/chris-yyau/busdriver/issues/108)

# [1.40.0](https://github.com/chris-yyau/busdriver/compare/v1.39.2...v1.40.0) (2026-05-17)


### Features

* **pr-grind:** Phase 0 helpers + Phase 1 terminal_status docs ([#102](https://github.com/chris-yyau/busdriver/issues/102)) ([8a3f046](https://github.com/chris-yyau/busdriver/commit/8a3f046c21eba4951114cdf637c8a7c54653d0d1))

## [1.39.2](https://github.com/chris-yyau/busdriver/compare/v1.39.1...v1.39.2) (2026-05-17)


### Bug Fixes

* **codex:** require all properties in goal-result schema for OpenAI strict mode ([#103](https://github.com/chris-yyau/busdriver/issues/103)) ([e657742](https://github.com/chris-yyau/busdriver/commit/e657742651e61d0686e7663980dbd45f00a5d3ea))

## [1.39.1](https://github.com/chris-yyau/busdriver/compare/v1.39.0...v1.39.1) (2026-05-13)


### Bug Fixes

* **dispatch-cli:** per-mode droid --auto tiers + DROID_AUTO_LEVEL override ([#97](https://github.com/chris-yyau/busdriver/issues/97)) ([a436445](https://github.com/chris-yyau/busdriver/commit/a436445d5747a81ce0b27b8e377c1d48d25b9959))

# [1.39.0](https://github.com/chris-yyau/busdriver/compare/v1.38.0...v1.39.0) (2026-05-13)


### Features

* **pr-grind:** per-round litmus cap, pre-push commitlint, amend bypass ([#98](https://github.com/chris-yyau/busdriver/issues/98)) ([3efb937](https://github.com/chris-yyau/busdriver/commit/3efb937ad7ec2fe4b23a65a52553ec7b6f311b31)), closes [#94](https://github.com/chris-yyau/busdriver/issues/94) [#96](https://github.com/chris-yyau/busdriver/issues/96) [#94](https://github.com/chris-yyau/busdriver/issues/94) [#96](https://github.com/chris-yyau/busdriver/issues/96) [#96](https://github.com/chris-yyau/busdriver/issues/96)

# [1.38.0](https://github.com/chris-yyau/busdriver/compare/v1.37.0...v1.38.0) (2026-05-12)


### Features

* **codex-goal:** verifier-led codex handover loop ([#99](https://github.com/chris-yyau/busdriver/issues/99)) ([f1bd1c6](https://github.com/chris-yyau/busdriver/commit/f1bd1c6b3a1fbf7fa6600bfdddcd19b0eb102216))

# [1.37.0](https://github.com/chris-yyau/busdriver/compare/v1.36.0...v1.37.0) (2026-05-12)


### Features

* **pr-grind:** approver-gap + Copilot auto-resolve + policy bail + marker-merge race fix ([#94](https://github.com/chris-yyau/busdriver/issues/94)) ([e4f2695](https://github.com/chris-yyau/busdriver/commit/e4f26953d676c657f413fca6bf9e8491d33512e1)), closes [#93](https://github.com/chris-yyau/busdriver/issues/93)

# [1.36.0](https://github.com/chris-yyau/busdriver/compare/v1.35.2...v1.36.0) (2026-05-11)


### Features

* **council:** rename from roundtable, add Researcher voice via droid ([#93](https://github.com/chris-yyau/busdriver/issues/93)) ([68eafc4](https://github.com/chris-yyau/busdriver/commit/68eafc4b0c36b155463ec024d2ef7791451666fc))

## [1.35.2](https://github.com/chris-yyau/busdriver/compare/v1.35.1...v1.35.2) (2026-05-11)


### Bug Fixes

* **pr-grind:** commit-template length split + dogfooded refinements ([#91](https://github.com/chris-yyau/busdriver/issues/91)) ([6a6ad90](https://github.com/chris-yyau/busdriver/commit/6a6ad90061a5568c445d4e029f021439d842a318))

## [1.35.1](https://github.com/chris-yyau/busdriver/compare/v1.35.0...v1.35.1) (2026-05-11)


### Bug Fixes

* **pr-grind:** contract tightening from PR [#89](https://github.com/chris-yyau/busdriver/issues/89) dogfooding ([#90](https://github.com/chris-yyau/busdriver/issues/90)) ([d1f3664](https://github.com/chris-yyau/busdriver/commit/d1f36648c600f5aa975bd36a689bb1ab9efbec09))

# [1.35.0](https://github.com/chris-yyau/busdriver/compare/v1.34.1...v1.35.0) (2026-05-10)


### Features

* **pr-grind:** out-of-scope-acknowledged disposition + invariant 4 ([#89](https://github.com/chris-yyau/busdriver/issues/89)) ([8b06a75](https://github.com/chris-yyau/busdriver/commit/8b06a75975e7aad774cbe152d70cdddfbbe580a1)), closes [jikdak#129-derived](https://github.com/jikdak/issues/129-derived) [#129](https://github.com/chris-yyau/busdriver/issues/129)

## [1.34.1](https://github.com/chris-yyau/busdriver/compare/v1.34.0...v1.34.1) (2026-05-09)


### Bug Fixes

* **pr-grind:** bail on history-rewriting fixes (judgment, not tooling) ([#87](https://github.com/chris-yyau/busdriver/issues/87)) ([cd85287](https://github.com/chris-yyau/busdriver/commit/cd85287c628ae3f0d11b5e87a0b599e73fc18c0d)), closes [#86](https://github.com/chris-yyau/busdriver/issues/86) [#86](https://github.com/chris-yyau/busdriver/issues/86)

# [1.34.0](https://github.com/chris-yyau/busdriver/compare/v1.33.0...v1.34.0) (2026-05-09)


### Features

* **pr-grind:** per-bot ledger + bounded recovery-via-inline ([#86](https://github.com/chris-yyau/busdriver/issues/86)) ([f7cd168](https://github.com/chris-yyau/busdriver/commit/f7cd168c6214fe3434410f197e9ff6b4607c639d)), closes [hi#impact](https://github.com/hi/issues/impact)

# [1.33.0](https://github.com/chris-yyau/busdriver/compare/v1.32.0...v1.33.0) (2026-05-09)


### Features

* **pr-grind:** split --max into --max-fix and --max-wait budgets ([#84](https://github.com/chris-yyau/busdriver/issues/84)) ([612188a](https://github.com/chris-yyau/busdriver/commit/612188a1e8951705effa777f7d2a18c7f739318f)), closes [#80](https://github.com/chris-yyau/busdriver/issues/80)

# [1.32.0](https://github.com/chris-yyau/busdriver/compare/v1.31.0...v1.32.0) (2026-05-08)


### Features

* **pr-grind:** add check-runs ack tier for bots that don't post /reviews ([#83](https://github.com/chris-yyau/busdriver/issues/83)) ([77b37ba](https://github.com/chris-yyau/busdriver/commit/77b37bacfbd51fe77811d90be1a0959d1c4ce75c))

# [1.31.0](https://github.com/chris-yyau/busdriver/compare/v1.30.2...v1.31.0) (2026-05-08)


### Features

* **pr-grind:** file-backed fallback for worker RESULT block ([#82](https://github.com/chris-yyau/busdriver/issues/82)) ([beb72f2](https://github.com/chris-yyau/busdriver/commit/beb72f2d8e45dee4427b154232a60ac5f055ab40)), closes [#80](https://github.com/chris-yyau/busdriver/issues/80)

## [1.30.2](https://github.com/chris-yyau/busdriver/compare/v1.30.1...v1.30.2) (2026-05-08)


### Bug Fixes

* **pr-grind:** auto-fallback to --no-worktree when branch already checked out ([#78](https://github.com/chris-yyau/busdriver/issues/78)) ([298477f](https://github.com/chris-yyau/busdriver/commit/298477f06e50d4a2ab749204d551c53377dbc02c))

## [1.30.1](https://github.com/chris-yyau/busdriver/compare/v1.30.0...v1.30.1) (2026-05-08)


### Bug Fixes

* **pr-grind:** downgrade infra-error/rate-limit reviews to none in ack ledger ([#77](https://github.com/chris-yyau/busdriver/issues/77)) ([52b8685](https://github.com/chris-yyau/busdriver/commit/52b8685892b7ae8f3d26ff1a8300b1249ef29620)), closes [#CLI](https://github.com/chris-yyau/busdriver/issues/CLI)

# [1.30.0](https://github.com/chris-yyau/busdriver/compare/v1.29.3...v1.30.0) (2026-05-08)


### Features

* add Dependabot auto-merge workflow (tier-portable) ([#75](https://github.com/chris-yyau/busdriver/issues/75)) ([1418fea](https://github.com/chris-yyau/busdriver/commit/1418fea11dc6bcd26acee376222cf3ac4152eac7)), closes [chris-yyau/helmet#33](https://github.com/chris-yyau/helmet/issues/33)

## [1.29.3](https://github.com/chris-yyau/busdriver/compare/v1.29.2...v1.29.3) (2026-05-07)


### Bug Fixes

* **security:** close fail-open from set -e suspension in if-condition ([#74](https://github.com/chris-yyau/busdriver/issues/74)) ([1e4dfd9](https://github.com/chris-yyau/busdriver/commit/1e4dfd9366d185830ab86bae260972693c711447)), closes [chris-yyau/helmet#27](https://github.com/chris-yyau/helmet/issues/27) [Dive-And-Dev/growth-engine#45](https://github.com/Dive-And-Dev/growth-engine/issues/45) [Dive-And-Dev/chrisyau.me#105](https://github.com/Dive-And-Dev/chrisyau.me/issues/105) [chris-yyau/helmet#28](https://github.com/chris-yyau/helmet/issues/28) [#27](https://github.com/chris-yyau/busdriver/issues/27)

## [1.29.2](https://github.com/chris-yyau/busdriver/compare/v1.29.1...v1.29.2) (2026-05-06)


### Bug Fixes

* **pr-grind:** add Step 6.5 ack-ledger to inline Opus path ([#71](https://github.com/chris-yyau/busdriver/issues/71)) ([937426b](https://github.com/chris-yyau/busdriver/commit/937426b2294620e8f07dee26204183d8c02d9b21)), closes [#70](https://github.com/chris-yyau/busdriver/issues/70) [#70](https://github.com/chris-yyau/busdriver/issues/70) [#70](https://github.com/chris-yyau/busdriver/issues/70)

## [1.29.1](https://github.com/chris-yyau/busdriver/compare/v1.29.0...v1.29.1) (2026-05-06)


### Bug Fixes

* **pr-grind:** restore reviewer-bot triage + add ack ledger for slow bots ([#70](https://github.com/chris-yyau/busdriver/issues/70)) ([bebaa4b](https://github.com/chris-yyau/busdriver/commit/bebaa4b04d1863caf6c01bbc523dbe1599c489b1)), closes [#65](https://github.com/chris-yyau/busdriver/issues/65) [#44](https://github.com/chris-yyau/busdriver/issues/44)

# [1.29.0](https://github.com/chris-yyau/busdriver/compare/v1.28.2...v1.29.0) (2026-05-06)


### Features

* **skills:** wire grill-me into Phase 1 as optional intensifier ([#68](https://github.com/chris-yyau/busdriver/issues/68)) ([13a5949](https://github.com/chris-yyau/busdriver/commit/13a59497fea63c846b1c372c7cb25fa7119b986c))

## [1.28.2](https://github.com/chris-yyau/busdriver/compare/v1.28.1...v1.28.2) (2026-05-06)


### Bug Fixes

* **blueprint-review:** close shell-into-python heredoc injection in 4 sites ([#67](https://github.com/chris-yyau/busdriver/issues/67)) ([e02da10](https://github.com/chris-yyau/busdriver/commit/e02da10c6592737236777b14eb93915f358b8edc))

## [1.28.1](https://github.com/chris-yyau/busdriver/compare/v1.28.0...v1.28.1) (2026-05-06)


### Bug Fixes

* **blueprint-review:** repair high_issues_history YAML serialization + add regression test ([#66](https://github.com/chris-yyau/busdriver/issues/66)) ([3c4e75a](https://github.com/chris-yyau/busdriver/commit/3c4e75adc0b90291723a7f033a724b374b7fa2fd))

# [1.28.0](https://github.com/chris-yyau/busdriver/compare/v1.27.1...v1.28.0) (2026-05-05)


### Features

* **pr-grind:** Sonnet subagent dispatch + --opus opt-in (~5x cheaper grinds) ([#65](https://github.com/chris-yyau/busdriver/issues/65)) ([22d9966](https://github.com/chris-yyau/busdriver/commit/22d996671abdcaff05d8842db670fb54bf2e536f))

## [1.27.1](https://github.com/chris-yyau/busdriver/compare/v1.27.0...v1.27.1) (2026-05-05)


### Bug Fixes

* **gates:** align hash discipline + cwd resolution across gate scripts ([#64](https://github.com/chris-yyau/busdriver/issues/64)) ([89b0bf0](https://github.com/chris-yyau/busdriver/commit/89b0bf08e776ac7a6731a1d96dcdd7847216475c))

# [1.27.0](https://github.com/chris-yyau/busdriver/compare/v1.26.0...v1.27.0) (2026-05-01)


### Features

* **supplements:** add 4 GSD thinking-models supplements ([#62](https://github.com/chris-yyau/busdriver/issues/62)) ([9454ee2](https://github.com/chris-yyau/busdriver/commit/9454ee26b7ef783b9ffbea2294886f68e9641bf0))

# [1.26.0](https://github.com/chris-yyau/busdriver/compare/v1.25.4...v1.26.0) (2026-04-29)


### Features

* **skills:** import 4 skills from mattpocock/skills ([#56](https://github.com/chris-yyau/busdriver/issues/56)) ([4046757](https://github.com/chris-yyau/busdriver/commit/4046757194774cf968d450e6b5d8af59aee2bf6b))

## [1.25.4](https://github.com/chris-yyau/busdriver/compare/v1.25.3...v1.25.4) (2026-04-29)


### Bug Fixes

* blueprint-review convergence + orchestrator skip-file protocol ([#55](https://github.com/chris-yyau/busdriver/issues/55)) ([7d00e6e](https://github.com/chris-yyau/busdriver/commit/7d00e6e04ed1a623dd5a20c50774aac5c84befcd))

## [1.25.3](https://github.com/chris-yyau/busdriver/compare/v1.25.2...v1.25.3) (2026-04-19)


### Bug Fixes

* **codex:** retry on EAGAIN — concurrent companion session collisions ([#50](https://github.com/chris-yyau/busdriver/issues/50)) ([14d7b96](https://github.com/chris-yyau/busdriver/commit/14d7b9638ef713a09c041b7fc40d4387b60558e8))

## [1.25.2](https://github.com/chris-yyau/busdriver/compare/v1.25.1...v1.25.2) (2026-04-19)


### Bug Fixes

* **codex:** preserve codex error output on non-transient wrapper failure ([#48](https://github.com/chris-yyau/busdriver/issues/48)) ([fd43fa7](https://github.com/chris-yyau/busdriver/commit/fd43fa7d0f187bdcf0027d063219a8328206aefb))

## [1.25.1](https://github.com/chris-yyau/busdriver/compare/v1.25.0...v1.25.1) (2026-04-16)


### Reverts

* "ci: helmet audit fixes — bypass-audit, pinact perms, scorecard shell" ([46eca0b](https://github.com/chris-yyau/busdriver/commit/46eca0ba2fe8da8f228954523c15b40a7dc7eeb0))

# [1.25.0](https://github.com/chris-yyau/busdriver/compare/v1.24.0...v1.25.0) (2026-04-16)


### Features

* litmus short-circuit gate + weighted quorum ([#44](https://github.com/chris-yyau/busdriver/issues/44)) ([570eed5](https://github.com/chris-yyau/busdriver/commit/570eed5b28a49d0546f292fbe3067fd2ed9c9155))

# [1.24.0](https://github.com/chris-yyau/busdriver/compare/v1.23.1...v1.24.0) (2026-04-15)


### Features

* treat CodeScene as advisory (non-blocking) check ([#43](https://github.com/chris-yyau/busdriver/issues/43)) ([d3c5845](https://github.com/chris-yyau/busdriver/commit/d3c58456e31434c5795c7d833bad5574565ab77c))

## [1.23.1](https://github.com/chris-yyau/busdriver/compare/v1.23.0...v1.23.1) (2026-04-15)


### Bug Fixes

* register 10 adopted hooks in hooks.json, fix stale path ([#42](https://github.com/chris-yyau/busdriver/issues/42)) ([6cba362](https://github.com/chris-yyau/busdriver/commit/6cba36297cc4918e8a6970751a1fc6044eba3132))

# [1.23.0](https://github.com/chris-yyau/busdriver/compare/v1.22.0...v1.23.0) (2026-04-15)


### Features

* adopt 11 upstream hooks, update orchestrator routing ([#41](https://github.com/chris-yyau/busdriver/issues/41)) ([c5247d5](https://github.com/chris-yyau/busdriver/commit/c5247d5d3330964dafcf4f0d96d3afa822b8e412))

# [1.22.0](https://github.com/chris-yyau/busdriver/compare/v1.21.0...v1.22.0) (2026-04-15)


### Features

* litmus agents-only PR review when commits pre-reviewed ([#39](https://github.com/chris-yyau/busdriver/issues/39)) ([5a1b96f](https://github.com/chris-yyau/busdriver/commit/5a1b96fd1621f9f7c24f2d59fb30f70ab1e4df43))

# [1.21.0](https://github.com/chris-yyau/busdriver/compare/v1.20.16...v1.21.0) (2026-04-15)


### Features

* pr-grind merges by default, add --no-merge opt-out ([#37](https://github.com/chris-yyau/busdriver/issues/37)) ([f535dc8](https://github.com/chris-yyau/busdriver/commit/f535dc8d33a2ece938de90bbfd5cb8fade6cb54e))

## [1.20.16](https://github.com/chris-yyau/busdriver/compare/v1.20.15...v1.20.16) (2026-04-15)


### Bug Fixes

* improve CI-wait messaging in pre-merge gate and pr-grind ([#36](https://github.com/chris-yyau/busdriver/issues/36)) ([02fe6e7](https://github.com/chris-yyau/busdriver/commit/02fe6e7784315f0cb6c88c4a7bb20769c7e4a61c))

## [1.20.15](https://github.com/chris-yyau/busdriver/compare/v1.20.14...v1.20.15) (2026-04-14)


### Bug Fixes

* resolve gate bootstrap deadlocks in marker writer and pre-merge gate ([#35](https://github.com/chris-yyau/busdriver/issues/35)) ([cbf8c72](https://github.com/chris-yyau/busdriver/commit/cbf8c72b188cb59f7c3ab1e28f6ada7baad33bd6))

## [1.20.14](https://github.com/chris-yyau/busdriver/compare/v1.20.13...v1.20.14) (2026-04-14)


### Bug Fixes

* resolve plugin load failures from async hooks, timeouts, and PATH issues ([#34](https://github.com/chris-yyau/busdriver/issues/34)) ([f9f9d49](https://github.com/chris-yyau/busdriver/commit/f9f9d49a2e3955411498326450f3ae324a14af90))

## [1.20.13](https://github.com/chris-yyau/busdriver/compare/v1.20.12...v1.20.13) (2026-04-14)


### Bug Fixes

* add toctou fallback for design-reviewed bypass in pre-commit gate ([#33](https://github.com/chris-yyau/busdriver/issues/33)) ([49a5bcb](https://github.com/chris-yyau/busdriver/commit/49a5bcb7d71006e68a7a125606414d18ed1ddc98))

## [1.20.12](https://github.com/chris-yyau/busdriver/compare/v1.20.11...v1.20.12) (2026-04-14)


### Bug Fixes

* enforce CI check verification in pre-merge gate ([#32](https://github.com/chris-yyau/busdriver/issues/32)) ([1dad810](https://github.com/chris-yyau/busdriver/commit/1dad810178b4c2924db081ea869bf2bc77d33322))

## [1.20.11](https://github.com/chris-yyau/busdriver/compare/v1.20.10...v1.20.11) (2026-04-14)


### Bug Fixes

* update orchestrator refs for impeccable plugin migration ([#31](https://github.com/chris-yyau/busdriver/issues/31)) ([2e770d9](https://github.com/chris-yyau/busdriver/commit/2e770d91d5e50ea25ec77955056e36cbf13c6b5b))

## [1.20.10](https://github.com/chris-yyau/busdriver/compare/v1.20.9...v1.20.10) (2026-04-13)


### Bug Fixes

* preserve claude.json when spec_hash matches during cleanup ([029f933](https://github.com/chris-yyau/busdriver/commit/029f9332903cfe2dd3b6d096e26692110e0724c8))

## [1.20.9](https://github.com/chris-yyau/busdriver/compare/v1.20.8...v1.20.9) (2026-04-13)


### Bug Fixes

* pr-grind marker write order — write before merge, not after worktree cleanup ([94315da](https://github.com/chris-yyau/busdriver/commit/94315dadd3cf2e3d32893b484394b81f21492f25))

## [1.20.8](https://github.com/chris-yyau/busdriver/compare/v1.20.7...v1.20.8) (2026-04-13)


### Bug Fixes

* enforce pr-grind before merge and fix design review deadlock ([#30](https://github.com/chris-yyau/busdriver/issues/30)) ([1cf022c](https://github.com/chris-yyau/busdriver/commit/1cf022c046d0a9c4b94aac46fb838dbd8783142e))

## [1.20.7](https://github.com/chris-yyau/busdriver/compare/v1.20.6...v1.20.7) (2026-04-13)


### Bug Fixes

* detect unreviewed commits and audit BUILTIN/SKIPPED-NONE acceptance ([#28](https://github.com/chris-yyau/busdriver/issues/28)) ([2db347f](https://github.com/chris-yyau/busdriver/commit/2db347f725f963ebc7e67f770a6685ec46fa5dc2))

## [1.20.6](https://github.com/chris-yyau/busdriver/compare/v1.20.5...v1.20.6) (2026-04-10)


### Bug Fixes

* auto-invoke pr-grind after PR creation, ban premature auto-merge ([#27](https://github.com/chris-yyau/busdriver/issues/27)) ([a72b512](https://github.com/chris-yyau/busdriver/commit/a72b512933abf4e3915e8e1a1f77ef5eee6695fb)), closes [#10](https://github.com/chris-yyau/busdriver/issues/10)

## [1.20.5](https://github.com/chris-yyau/busdriver/compare/v1.20.4...v1.20.5) (2026-04-10)


### Bug Fixes

* rename "self-review" to "sanity check" to prevent blueprint-review skip ([#26](https://github.com/chris-yyau/busdriver/issues/26)) ([2f0b917](https://github.com/chris-yyau/busdriver/commit/2f0b917f40beef01794da152d4c04e1c3520d730))

## [1.20.4](https://github.com/chris-yyau/busdriver/compare/v1.20.3...v1.20.4) (2026-04-10)


### Bug Fixes

* handle exit code 3 (BUILTIN_FALLBACK) in blueprint-review dispatch ([#25](https://github.com/chris-yyau/busdriver/issues/25)) ([e9de7a9](https://github.com/chris-yyau/busdriver/commit/e9de7a962c3b1095677f5174bc02aaecd403b221))

## [1.20.3](https://github.com/chris-yyau/busdriver/compare/v1.20.2...v1.20.3) (2026-04-10)


### Bug Fixes

* use heredoc stdin for dispatch prompts to prevent shell escaping bugs ([#24](https://github.com/chris-yyau/busdriver/issues/24)) ([5584d4b](https://github.com/chris-yyau/busdriver/commit/5584d4b9e1d3054ea8798917d04a6bd98ef18401))

## [1.20.2](https://github.com/chris-yyau/busdriver/compare/v1.20.1...v1.20.2) (2026-04-09)


### Bug Fixes

* capture PIDs in roundtable dispatch to prevent orphaned processes ([#23](https://github.com/chris-yyau/busdriver/issues/23)) ([0176a97](https://github.com/chris-yyau/busdriver/commit/0176a973626f9722492bb24778d81b862b031a85))

## [1.20.1](https://github.com/chris-yyau/busdriver/compare/v1.20.0...v1.20.1) (2026-04-09)


### Bug Fixes

* filter resolved/outdated threads in pr-grind ([#22](https://github.com/chris-yyau/busdriver/issues/22)) ([9775580](https://github.com/chris-yyau/busdriver/commit/9775580438402474e7e7969c68d19840beae1a30))

# [1.20.0](https://github.com/chris-yyau/busdriver/compare/v1.19.3...v1.20.0) (2026-04-09)


### Bug Fixes

* scope RELEASE_TOKEN to release environment ([914969b](https://github.com/chris-yyau/busdriver/commit/914969bdbc81b56e35ccec13913e4f4280dbf69d))
* use RELEASE_TOKEN for semantic-release push and downgrade pinact permissions ([71c74e6](https://github.com/chris-yyau/busdriver/commit/71c74e6ee3060eda885fda5dffee6c91fc1949cc))


### Features

* wire automatic version sync into release pipeline ([72de6f7](https://github.com/chris-yyau/busdriver/commit/72de6f70a9c7f98c52d2e49ff7542d61f5521df9))
