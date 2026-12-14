# Versions and tags

cheri-pit is one repository with three things in it — the tool, the porting guide, and the
ports collection — and each has its own tag stream. This page explains what each tag marks,
who creates it, and how to get from a port back to the tool and guide that produced it.

## The three tag streams

| Stream | Example | Marks | Created by |
|--------|---------|-------|------------|
| Tool | `v0.3.11` | A milestone of the plugin, scripts, schemas, and CI | A maintainer, by hand, on `main` |
| Guide | `guide-v1.0.43` | A version of the CHERI Porting Guide (`guide/`) | The plugin, at the end of a port (Phase 8) |
| Ports | `ports-v1.0.43` | The commit that added or updated one port recipe (`projects/<name>/`) | The plugin, at the end of a port (Phase 8) |

### Tool tags — `vX.Y.Z`

A tool tag marks a reviewable chunk of work on the plugin (`plugins/cheri-pit/`), the scripts
(`scripts/`), the schemas (`projects/schema/`), and CI. Tool tags are annotated, and the tag
message is a one-line summary of the chunk:

```sh
git tag -l 'v*' -n1 --sort=v:refname   # every tool tag with its summary
git show v0.3.11                       # one tag's message and the commit it points to
```

The tool's version is also recorded in `plugins/cheri-pit/.plugin/plugin.json` and
`.plugin/marketplace.json`. CI (`scripts/ci/check_versions.py`) checks that the two
agree and, where tags are available, that neither is behind the latest tool tag.

### Guide and ports tags — `guide-vX.Y.Z` and `ports-vX.Y.Z`

These two streams share **one counter**, the version number in `guide/VERSION`. When a port
finishes, Phase 8 of the plugin:

1. **Bumps the version.** `bump-version.sh` reads `guide/VERSION` as committed at `HEAD`,
   increments the patch number, and skips any number already used by a `guide-v` or `ports-v`
   tag.
2. **Commits and tags the recipe.** `commit-deliverables.sh recipe <name>` commits
   `projects/<name>/` and creates the annotated tag `ports-vX.Y.Z`, with the message
   `Port: <name>`.
3. **Commits and tags the guide.** `commit-deliverables.sh guide <name>` commits the guide
   changes the port produced and creates the annotated tag `guide-vX.Y.Z`, with the message
   `Guide vX.Y.Z — <name> port`.

So each port produces a matching pair: `ports-v1.0.43` and `guide-v1.0.43` come from the same
port run, one commit after the other. A guide version therefore means "the guide as updated by
that port", not a separately planned guide release.

Phase 8 runs on the port's own branch, `cheri-pit/<name>`, so these tags are created **before**
that branch is merged into `main`. A tag only describes `main`'s history if its branch was
merged:

```sh
git tag --merged main -l 'guide-v*' --sort=v:refname   # guide versions that are part of main
git tag --merged main -l 'ports-v*' --sort=v:refname   # port tags that are part of main
git tag -l 'ports-v*' -n1 --sort=v:refname        # which port each ports-v tag belongs to
```

## From a port to the tool and guide that produced it

Start from the commit that added the port's `project.yaml`:

```sh
c=$(git log --diff-filter=A --format=%H -- projects/<name>/project.yaml | tail -1)

git describe --tags --match 'v*' --abbrev=0 "$c"   # latest tool tag before the port
git show "$c:guide/VERSION"                        # guide version in the tree at that point
git log --oneline -1 "$c"                          # the commit itself
```

To reproduce the repository as it was when the port landed, check out that commit
(`git switch --detach "$c"`) or the nearest tool tag.

`project.yaml` itself records:

- `upstream.ref` — the exact upstream commit the patch applies to.
- `guide_version` — the guide version the port was made against: `guide/VERSION` when the port
  started. Values marked `# reconstructed from git` were filled in afterwards from the guide
  version at the commit that first added the port.
- `model_versions` — the model ids that ran the port, collected from the session transcripts;
  `[unknown]` when they could not be read.
- `status` — `wip` (recipe complete, not yet validated) or `ported` (validated by CI).
- `validation` — present only on `ported` ports: the hash of the recipe files that were
  validated (`recipe_hash`), when (`validated_at`), an image digest from the validation build
  (`base_image_digest`), and an identifier for the CI job (`runner`). If the recipe has been edited since, its
  `recipe_hash` no longer matches and the corpus check fails.
