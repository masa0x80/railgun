-- Rex の init.lua から読み込む設定
---@diagnostic disable: undefined-global

-- zsh では Enter と space で Railgun のキーワードを展開するので、次のキーを区別できるようにする（railgun.zsh で受け取る）
--   ctrl+m: 展開だけして、実行しない / shift+space: 展開せずに空白を入力
-- 端末ではそれぞれ Enter、space と同じ文字になるため、zsh が入力を待っているときだけ別の文字を送る
for key, sequence in pairs({ ["ctrl+m"] = "\27[109;5u", ["shift+space"] = "\27[32;2u" }) do
	rex.bind(key, function(ctx, _)
		local function terminal(method, args)
			return rex.call("block.method", {
				session_id = ctx.session_id,
				block_id = ctx.block_id,
				method = method,
				args = args,
			})
		end
		local proc = terminal("process")
		if proc == nil or proc.foreground == nil or proc.foreground.name ~= "zsh" then
			return false
		end
		-- canonical なら、zsh の入力行ではなく read などが読んでいる
		local mode = terminal("input_mode")
		if mode == nil or mode.canonical then
			return false
		end
		local _, err = terminal("write", { data = sequence })
		return err == nil
	end)
end

-- Railgun の「Rex のタブを検索」で選んだタブを表示する
-- 表示の切り替えはアプリ自身のアクションでしかできないので、Railgun が書いた行き先を読んでアプリに任せる
rex.action({
	name = "railgun_show_tab",
	title = "Show Tab Selected in Railgun",
	run = function(_, _)
		local file = io.open(os.getenv("HOME") .. "/Library/Application Support/Railgun/rex-tab", "r")
		local line = file and file:read("*l") or ""
		if file ~= nil then
			file:close()
		end
		local session_id, window_id = line:match("^(session:[%x-]+) (window:[%x-]+)$")
		if session_id == nil then
			error("Railgun でタブが選ばれていません", 0)
		end
		rex.client.queue("session.select", { session_id = session_id, window_id = window_id })
	end,
})
