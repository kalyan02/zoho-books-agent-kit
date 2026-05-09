# zoho-books-agent-kit — install / symlink targets
#
# Layouts:
#   user-scope:    ~/.claude/skills/zoho-books/SKILL.md
#   project-scope: <DEST>/.claude/skills/zoho-books/SKILL.md
#
# Run `make help` for the full target list.

SKILL_NAME := zoho-books
SRC_DIR    := $(CURDIR)
SRC_FILE   := $(SRC_DIR)/SKILL.md

HOME_BASE  := $(HOME)/.claude/skills
HOME_DIR   := $(HOME_BASE)/$(SKILL_NAME)
HOME_FILE  := $(HOME_DIR)/SKILL.md

# Project-scope: caller passes DEST=/path/to/project
PROJ_DIR   := $(if $(DEST),$(DEST)/.claude/skills/$(SKILL_NAME),)
PROJ_FILE  := $(if $(DEST),$(PROJ_DIR)/SKILL.md,)

.DEFAULT_GOAL := help

.PHONY: help install link install-project link-project uninstall uninstall-project show-path check

help:
	@echo "zoho-books-agent-kit installer"
	@echo ""
	@echo "User-scope (Claude Code, all projects):"
	@echo "  make install              Copy SKILL.md to $(HOME_DIR)/"
	@echo "  make link                 Symlink it instead (tracks git pulls)"
	@echo "  make uninstall            Remove the user-scope install/symlink"
	@echo ""
	@echo "Project-scope (single repo) — pass DEST=/path/to/project:"
	@echo "  make install-project DEST=/path/to/project"
	@echo "  make link-project    DEST=/path/to/project"
	@echo "  make uninstall-project DEST=/path/to/project"
	@echo ""
	@echo "Other agents:"
	@echo "  make show-path            Print absolute path of SKILL.md"
	@echo ""
	@echo "Diagnostics:"
	@echo "  make check                Show what is currently installed where"

# ---- user scope -----------------------------------------------------------

install: $(SRC_FILE)
	@mkdir -p "$(HOME_DIR)"
	@if [ -L "$(HOME_FILE)" ]; then rm "$(HOME_FILE)"; fi
	@cp "$(SRC_FILE)" "$(HOME_FILE)"
	@echo "✓ copied $(SRC_FILE) → $(HOME_FILE)"

link: $(SRC_FILE)
	@mkdir -p "$(HOME_DIR)"
	@if [ -e "$(HOME_FILE)" ] || [ -L "$(HOME_FILE)" ]; then rm "$(HOME_FILE)"; fi
	@ln -s "$(SRC_FILE)" "$(HOME_FILE)"
	@echo "✓ symlinked $(HOME_FILE) → $(SRC_FILE)"

uninstall:
	@if [ -e "$(HOME_FILE)" ] || [ -L "$(HOME_FILE)" ]; then \
	  rm "$(HOME_FILE)"; \
	  rmdir "$(HOME_DIR)" 2>/dev/null || true; \
	  echo "✓ removed $(HOME_FILE)"; \
	else \
	  echo "(nothing at $(HOME_FILE))"; \
	fi

# ---- project scope --------------------------------------------------------

install-project: _require_dest $(SRC_FILE)
	@mkdir -p "$(PROJ_DIR)"
	@if [ -L "$(PROJ_FILE)" ]; then rm "$(PROJ_FILE)"; fi
	@cp "$(SRC_FILE)" "$(PROJ_FILE)"
	@echo "✓ copied $(SRC_FILE) → $(PROJ_FILE)"

link-project: _require_dest $(SRC_FILE)
	@mkdir -p "$(PROJ_DIR)"
	@if [ -e "$(PROJ_FILE)" ] || [ -L "$(PROJ_FILE)" ]; then rm "$(PROJ_FILE)"; fi
	@ln -s "$(SRC_FILE)" "$(PROJ_FILE)"
	@echo "✓ symlinked $(PROJ_FILE) → $(SRC_FILE)"

uninstall-project: _require_dest
	@if [ -e "$(PROJ_FILE)" ] || [ -L "$(PROJ_FILE)" ]; then \
	  rm "$(PROJ_FILE)"; \
	  rmdir "$(PROJ_DIR)" 2>/dev/null || true; \
	  echo "✓ removed $(PROJ_FILE)"; \
	else \
	  echo "(nothing at $(PROJ_FILE))"; \
	fi

_require_dest:
	@if [ -z "$(DEST)" ]; then \
	  echo "error: DEST=/path/to/project is required for project-scope targets" >&2; \
	  exit 2; \
	fi

# ---- misc -----------------------------------------------------------------

show-path:
	@echo "$(SRC_FILE)"

check:
	@echo "Source:"
	@echo "  $(SRC_FILE)"
	@if [ -e "$(SRC_FILE)" ]; then echo "    ✓ exists"; else echo "    ✗ missing"; fi
	@echo ""
	@echo "User-scope ($(HOME_FILE)):"
	@if [ -L "$(HOME_FILE)" ]; then \
	  echo "    ✓ symlink → $$(readlink "$(HOME_FILE)")"; \
	elif [ -f "$(HOME_FILE)" ]; then \
	  echo "    ✓ regular copy"; \
	else \
	  echo "    (not installed)"; \
	fi
	@if [ -n "$(DEST)" ]; then \
	  echo ""; \
	  echo "Project-scope ($(PROJ_FILE)):"; \
	  if [ -L "$(PROJ_FILE)" ]; then \
	    echo "    ✓ symlink → $$(readlink "$(PROJ_FILE)")"; \
	  elif [ -f "$(PROJ_FILE)" ]; then \
	    echo "    ✓ regular copy"; \
	  else \
	    echo "    (not installed)"; \
	  fi; \
	fi
