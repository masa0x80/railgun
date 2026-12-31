APP := dist/Railgun.app
# 署名用の証明書名。環境変数 LOCAL_CODESIGN_IDENTITY があれば使い、なければインストール済みの版と同じ証明書を使う。
# 署名が変わると macOS の権限が無効になるため、変数のないシェルから実行しても証明書を保つ。
# どれもなければ "-"（アドホック署名）になり、ビルドし直すたびに権限の再許可が必要になる
CODESIGN_IDENTITY ?= $(or $(LOCAL_CODESIGN_IDENTITY),$(INSTALLED_IDENTITY),-)
INSTALLED_IDENTITY = $(shell codesign -dvv "$(INSTALL_DIR)/Railgun.app" 2>&1 | sed -n 's/^Authority=//p' | head -1)
INSTALL_DIR ?= /Applications
INSTALLED_BINARY = $(INSTALL_DIR)/Railgun.app/Contents/MacOS/Railgun

.PHONY: app icon test install quit run clean

app:
	swift build -c release --product Railgun
	rm -rf $(APP)
	mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	cp "$$(swift build -c release --show-bin-path)/Railgun" $(APP)/Contents/MacOS/
	cp Resources/Info.plist $(APP)/Contents/
	cp Resources/Assets.car Resources/AppIcon.icns Resources/railgun.zsh Resources/railgun.lua $(APP)/Contents/Resources/
	codesign --force --sign "$(CODESIGN_IDENTITY)" $(APP)

# AppIcon.icon を直したときだけ実行する（Xcode が必要）。結果の Assets.car と AppIcon.icns もコミットする
icon:
	@dir=$$(mktemp -d) && \
	xcrun actool "$(CURDIR)/Resources/AppIcon.icon" --compile "$(CURDIR)/Resources" --app-icon AppIcon \
		--platform macosx --minimum-deployment-target 15.4 --output-partial-info-plist "$$dir/partial.plist"; \
	status=$$?; rm -r "$$dir"; exit $$status

test:
	swift test

# インストール済みの Railgun が動いていれば終了し、終わるまで待つ
quit:
	@pkill -f "^$(INSTALLED_BINARY)" || exit 0; \
	for _ in $$(seq 50); do pgrep -f "^$(INSTALLED_BINARY)" >/dev/null || exit 0; sleep 0.1; done; \
	echo "Railgun を終了できませんでした" >&2; exit 1

# ビルドに失敗したときは、動いている Railgun をそのまま残す
install: app
	@$(MAKE) --no-print-directory quit
	rm -rf "$(INSTALL_DIR)/Railgun.app"
	cp -R $(APP) "$(INSTALL_DIR)/"

# 開発中はこれだけで、ビルド・置き換え・再起動まで行う
run: install
	open "$(INSTALL_DIR)/Railgun.app"

clean:
	rm -rf .build dist
