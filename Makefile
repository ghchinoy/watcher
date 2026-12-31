.PHONY: help build release-macos install clean run update-bd prune build-daemon check-bd-skew

APP_NAME = Watcher.app
# Use absolute path for the build directory so the symlink resolves correctly from anywhere
BUILD_DIR = $(CURDIR)/build/macos/Build/Products/Release
INSTALL_DIR = /Applications
MACOS_SIGN_ID ?= -
NOTARY_PROFILE ?= AC_NOTARY_PROFILE

.DEFAULT_GOAL := help

help: ## Show this help message
	@echo "Usage: make [target]"
	@echo ""
	@echo "Targets:"
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  %-14s %s\n", $$1, $$2}'

build: build-daemon ## Build the macOS release app, bundle portable daemon/ICU, and sign inside-out
	@echo "Building $(APP_NAME) for macOS..."
	flutter build macos --release
	@SIGN_ID="$(MACOS_SIGN_ID)" SKIP_NOTARIZE=1 BUILD_DMG=0 \
		APP_PATH="$(BUILD_DIR)/$(APP_NAME)" \
		DAEMON_BIN="$(CURDIR)/daemon/watcher-daemon" \
		./packaging/package_macos.sh
	@$(MAKE) prune

release-macos: build-daemon ## Build, sign inside-out, notarize, staple, and package dist/Watcher-macOS.dmg
	@echo "Building signed release $(APP_NAME) + DMG for macOS..."
	flutter build macos --release
	@SIGN_ID="$(MACOS_SIGN_ID)" NOTARY_PROFILE="$(NOTARY_PROFILE)" BUILD_DMG=1 \
		APP_PATH="$(BUILD_DIR)/$(APP_NAME)" \
		DAEMON_BIN="$(CURDIR)/daemon/watcher-daemon" \
		./packaging/package_macos.sh
	@$(MAKE) prune

prune: ## Prune intermediate build files to save space
	@echo "Pruning intermediate build artifacts..."
	@rm -rf build/macos/Build/Intermediates.noindex
	@rm -rf build/macos/ModuleCache.noindex
	@rm -rf build/macos/Build/Products/Release/FlutterMacOS.framework.dSYM
	@find build/macos/Build/Products/Release -maxdepth 1 -not -name "Watcher.app" -not -name "Release" -exec rm -rf {} + 2>/dev/null || true

ICU4C_PREFIX ?= $(shell d=$$(brew --prefix icu4c 2>/dev/null); if [ -d "$$d/include" ]; then echo "$$d"; elif [ -d "/opt/homebrew/opt/icu4c/include" ]; then echo "/opt/homebrew/opt/icu4c"; elif [ -d "/usr/local/opt/icu4c/include" ]; then echo "/usr/local/opt/icu4c"; fi)

build-daemon: check-bd-skew ## Build the Go daemon
	@echo "Building watcher-daemon..."
	cd daemon && CGO_CFLAGS="-I$(ICU4C_PREFIX)/include" CGO_LDFLAGS="-L$(ICU4C_PREFIX)/lib" CGO_CXXFLAGS="-std=c++17 -I$(ICU4C_PREFIX)/include" go build -o watcher-daemon

check-bd-skew: ## Check for version skew between installed bd CLI and embedded beads dependency
	@CLI_VER=$$(bd version 2>/dev/null | head -n 1 | awk '{print $$3}' || echo "unknown"); \
	EMBEDDED_VER=$$(cd daemon && go list -m github.com/steveyegge/beads | awk '{print $$2}'); \
	echo "Installed bd CLI version: $$CLI_VER"; \
	echo "Embedded daemon beads version: $$EMBEDDED_VER"; \
	if [ "$$CLI_VER" != "$$EMBEDDED_VER" ] && [ "$$CLI_VER" != "unknown" ]; then \
		echo "Notice: Version info — bd CLI ($$CLI_VER) vs daemon beads ($$EMBEDDED_VER)."; \
	fi

update-bd: ## Update the embedded beads dependency to the latest development commit (main)
	@echo "Updating github.com/steveyegge/beads to @main..."
	@cd daemon && go get github.com/steveyegge/beads@main && go mod tidy
	@LATEST=$$(cd daemon && go list -m github.com/steveyegge/beads | awk '{print $$2}'); \
	echo "Successfully updated to version $$LATEST."; \
	echo "Run 'make install' to rebuild Watcher."

install: build ## Build and install a symlink to /Applications
	@echo "Installing $(APP_NAME) alias to $(INSTALL_DIR)..."
	@rm -rf $(INSTALL_DIR)/$(APP_NAME)
	@ln -s $(BUILD_DIR)/$(APP_NAME) $(INSTALL_DIR)/$(APP_NAME)
	@echo "Installed successfully! You can now open $(APP_NAME) from your Applications folder or Spotlight."

run: ## Run the app in debug mode
	flutter run -d macos

clean: ## Clean the Flutter build cache
	flutter clean
