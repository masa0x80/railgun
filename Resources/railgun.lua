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
