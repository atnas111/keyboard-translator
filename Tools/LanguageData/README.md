# Offline word lists

The Swift app reads the two checked-in lexicons. Normal builds and typing
need no Python installation, package downloads or network connection.

To reproduce the files, run the following from the project root using
Python 3 with `msgpack` or the copy bundled with pip.

```sh
python3 Tools/LanguageData/generate.py --check
```

The generator verifies SHA-256 for both source files at a pinned
[wordfreq revision](https://github.com/rspeer/wordfreq/tree/912caf64b657478d1dff1138efdc078947d54bb1/wordfreq/data).
For offline verification, add `--source-dir PATH` pointing to a directory
containing `small_en.msgpack.gz` and `small_ru.msgpack.gz`. Omit `--check`
to regenerate the files after changing the generator or the notices.

Each file begins with the byte length of its UTF-8 notice as an unsigned
32-bit little-endian integer, followed by the full contents of
[`THIRD_PARTY_NOTICES.md`](../../THIRD_PARTY_NOTICES.md). The remaining bytes
encode records in descending frequency order until end of file.

| Field | Encoding |
|---|---|
| Word length in bytes | Unsigned 8-bit integer |
| Zipf frequency × 100 | Unsigned 16-bit little-endian integer |
| Lowercase word | Exactly the specified number of UTF-8 bytes |

The English list retains 28,001 words matching `[a-z]+`. The Russian list
retains 59,533 words matching `[а-яё]+`, preserving the difference between
`ё` and `е`. A score of 400 means roughly ten occurrences per million
tokens. Prefix counts measure distinct spellings, not probabilities.

The data and derived lists are [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).
Keep the embedded notices with both lists when redistributing them.
