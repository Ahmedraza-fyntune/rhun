# Shared completion item layout and source constants (complete.s, wordcomplete.s)

.equ CP_CHOICES, 1
.equ CP_WORDS, 2                # native document word completions

# an item of the list
STRUCT
F CI_ext, 8                     # EXT* that gave it (0 for native items)
F CI_o1, 8                      # the range it replaces, byte offsets, as it was asked for
F CI_o2, 8
F CI_req, 8                     # the cursor when it was asked for: o2 past it moves with typing
F CI_off, 8                     # its bytes in cp_bytes: label, insert, detail, extra
F CI_llen, 4
F CI_ilen, 4
F CI_dlen, 4
F CI_xlen, 4
F CI_kind, 4
F CI_flags, 4                   # CF_*: what its complete-items records say
F CI_serial, 4                  # unique for the session: a resolve answer finds its item by it
F CI_pad, 4
F CI_r2, 8                      # the replace range's end (as CI_o2; it starts at CI_o1), or -1
F CI_ver, 8                     # the document's version the list was asked at
ENDSTRUCT CI_SIZE

# complete-items (docs/extensions/v1.1.md): an item's flags from its EXTRA records
.equ CF_PRESELECT, 1
.equ CF_DEPRECATED, 2
.equ CF_ADJUST, 4               # later lines of INSERT get the insertion line's indentation
.equ CF_AFTER_SIG, 8            # signature help after accepting
.equ CF_AFTER_COMPLETE, 16      # a new list after accepting
.equ CF_RESOLVE, 32             # it has resolve data
.equ CF_RESOLVE_EDITS, 64       # its resolve answer may add edits: accepting waits for it
.equ CF_RESOLVED, 128           # its resolve answer came (or failed)
.equ CF_REPLACE, 256            # a replace range
.equ CF_FILTER, 512             # a filter text
.equ CF_RESOLVING, 1024         # its resolve request is out
.equ CF_COMMIT, 2048            # commit characters
.equ CF_SUFFIX, 4096
.equ CF_WC_BEFORE, 0x10000      # wordcomplete: word appeared before the cursor
