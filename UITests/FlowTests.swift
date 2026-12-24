import XCTest

final class FlowTests: XCTestCase {
    let app = XCUIApplication()
    let small = ProcessInfo.processInfo.environment["SMALL"] == "1"

    override func setUp() { continueAfterFailure = true; app.launchEnvironment["SEED"] = "1" }

    func shot(_ name: String) {
        let dir = small ? "/tmp/shots-small" : "/tmp/shots"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }
    func text(_ part: String) -> XCUIElement {
        app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }
    func button(_ start: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
    }
    func wait(_ e: XCUIElement, _ t: TimeInterval = 20, _ why: String = "", line: UInt = #line) {
        let ok = e.waitForExistence(timeout: t)
        if !ok { shot("fail-line\(line)") }
        XCTAssertTrue(ok, why, line: line)
    }
    func back() { app.navigationBars.buttons.element(boundBy: 0).tap(); sleep(1) }
    func look(_ layout: String?, _ skin: String?) {
        app.buttons["外观：换排版和背景"].tap()
        wait(app.staticTexts["外观"])
        if let layout { app.buttons[layout].tap() }
        if let skin { app.buttons[skin].tap() }
        sleep(1)
    }
    func closeSheet() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap(); sleep(1)
    }

    func dial(_ label: String, _ dx: CGFloat, _ dy: CGFloat) {
        let c = app.buttons[label].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        c.press(forDuration: 0.05, thenDragTo: c.withOffset(CGVector(dx: dx, dy: dy))); usleep(400_000)
    }
    func has(_ label: String, line: UInt = #line) { XCTAssertTrue(app.buttons[label].waitForExistence(timeout: 2), label, line: line) }

    func testC_dial() throws {
        app.launchEnvironment["RESET"] = "1"
        app.launch(); wait(app.buttons["连接 东京 01"])
        let y = app.buttons["连接 洛杉矶 02"].frame.minY
        dial("连接 东京 01", -30, 0); has("编辑 东京 01"); shot("50-dial-edit")
        dial("编辑 东京 01", 0, -30); has("删除 东京 01"); shot("51-dial-delete")
        dial("删除 东京 01", 0, 30); has("编辑 东京 01")
        dial("编辑 东京 01", 30, 0); has("连接 东京 01")
        dial("连接 洛杉矶 02", 0, 30); has("删除 洛杉矶 02")
        XCTAssertEqual(app.buttons["删除 洛杉矶 02"].frame.minY, y, accuracy: 2)
        // 拨另一台，这台回到连接
        dial("连接 法兰克福 03", 0, -30); has("编辑 法兰克福 03"); has("连接 洛杉矶 02")
        app.buttons["编辑 法兰克福 03"].tap(); wait(app.buttons["取消"]); app.buttons["取消"].firstMatch.tap(); sleep(1)
        has("连接 法兰克福 03")
        dial("连接 新加坡 04", 30, 0); app.buttons["删除 新加坡 04"].tap()
        wait(app.alerts.buttons["取消"]); shot("52-delete-alert"); app.alerts.buttons["取消"].tap(); sleep(1); has("连接 新加坡 04")
        dial("连接 新加坡 04", 30, 0); app.buttons["删除 新加坡 04"].tap(); wait(app.alerts.buttons["删除"]); app.alerts.buttons["删除"].tap(); sleep(1)
        XCTAssertFalse(app.buttons["连接 新加坡 04"].exists)
        // 不动它，5 秒后自己回去
        dial("连接 东京 01", -30, 0); has("编辑 东京 01"); sleep(6); has("连接 东京 01")
        app.buttons["连接 东京 01"].tap(); sleep(2); XCTAssertFalse(app.buttons["连接 洛杉矶 02"].exists)
    }

    func testD_fx() throws {
        app.launchEnvironment["RESET"] = "1"; app.launchEnvironment["FX"] = "1"
        app.launch(); wait(app.buttons["连接 东京 01"]); sleep(6); shot("60-fire-default")
        app.buttons["背景动画：下雨和烟花"].tap(); wait(text("从 1044 种里随机放")); sleep(2); shot("61-panel-fire")
        wait(text("正在出声"), 8)
        app.buttons["爱心"].tap(); wait(text("爱心")); sleep(2); shot("62-heart")
        app.buttons["收藏"].tap(); has("取消收藏")
        app.buttons["下雨"].tap(); wait(text("共 864 种")); app.buttons["暴雨"].tap(); app.buttons["雨伞"].tap(); sleep(2); shot("63-panel-rain")
        wait(text("暴雨 · 雨伞 · 青蛙")); app.buttons["随机换一个"].tap(); sleep(1); app.buttons["雨伞"].tap(); app.buttons["暴雨"].tap()
        app.swipeUp(); sleep(1); shot("64-panel-large"); app.buttons["完成"].tap(); sleep(2); shot("65-rain-cream")
        look(nil, "纯黑"); closeSheet(); sleep(1); shot("66-rain-black")
        app.buttons["脚本"].tap(); sleep(2); shot("67-scripts-rain"); app.buttons["服务器"].tap(); sleep(1)
        app.buttons["连接 东京 01"].tap(); sleep(3); shot("68-terminal")
        if app.buttons["取消"].exists { app.buttons["取消"].firstMatch.tap(); sleep(1) }
        back(); sleep(2); shot("69-back")
        // 去后台再回来
        XCUIDevice.shared.press(.home); sleep(2); app.activate(); sleep(3); shot("70-foreground")
        app.launchEnvironment["RESET"] = nil; app.terminate(); app.launch(); sleep(4); shot("71-relaunch-rain")
        app.buttons["背景动画：下雨和烟花"].tap(); wait(text("共 864 种")); wait(text("正在出声"), 8)
        app.buttons["无"].tap(); sleep(1); app.buttons["完成"].tap(); sleep(1); shot("72-none")
    }

    func testA_looks() {
        app.launchEnvironment["RESET"] = "1"
        app.launch()
        sleep(3); shot("01-servers-cream")
        app.buttons["脚本"].tap(); sleep(2); shot("02-grid-cream")
        app.swipeUp(); sleep(1); shot("03-grid-bottom")
        app.swipeDown()
        for (i, pair) in [("舞台", "纯黑"), ("清单", "浅粉"), ("舞台", "抹茶"), ("清单", "纯黑"), ("宫格", "纯黑"), ("宫格", "抹茶"), ("宫格", "浅粉")].enumerated() {
            look(pair.0, pair.1)
            if i == 0 { shot("10-look-sheet") }
            closeSheet(); shot("1\(i + 1)-\(pair.0)-\(pair.1)")
        }
        app.buttons["服务器"].tap(); sleep(1); shot("20-servers-rose")
        app.buttons["迁移"].tap(); sleep(1); shot("21-migration-rose")
        app.buttons["服务器"].tap(); sleep(1)
        look(nil, "纯黑"); closeSheet(); shot("22-servers-black")
        dial("连接 东京 01", -30, 0); app.buttons["编辑 东京 01"].tap(); sleep(1); shot("23-edit-black")
        app.buttons["取消"].firstMatch.tap(); sleep(1)
        // 重开后记住选择
        look(nil, "抹茶"); closeSheet()
        app.launchEnvironment["RESET"] = nil
        app.terminate(); app.launch(); sleep(2); shot("24-relaunch-tea")
    }

    func testB_flow() throws {
        try XCTSkipIf(small)
        app.launchEnvironment["RESET"] = "1"
        app.launch()
        wait(app.buttons["连接 东京 01"]); app.buttons["连接 东京 01"].tap()
        wait(app.buttons["信任并连接"]); shot("30-connecting"); app.buttons["信任并连接"].tap()
        wait(app.staticTexts["已连接"]); sleep(2); shot("31-connected"); back()

        app.buttons["脚本"].tap(); sleep(1)
        // 没跑过
        button("查看 融合怪").tap(); wait(text("还没有跑过融合怪")); shot("32-empty"); back()
        // CF 倒数取消
        button("运行 一键 CF").tap(); wait(app.buttons["取消"], 3); shot("33-cf-countdown"); app.buttons["取消"].tap()
        wait(text("已取消")); back()
        // 换 VPS：另一台没信任过，要问指纹
        button("TcpQuality 在").tap(); wait(app.buttons["洛杉矶 02"]); shot("34-picker"); app.buttons["洛杉矶 02"].tap(); sleep(1)
        XCTAssertTrue(app.buttons["TcpQuality 在 洛杉矶 02 上跑"].exists)
        button("查看 TcpQuality").tap(); wait(app.buttons["信任并继续"]); shot("35-fp"); app.buttons["信任并继续"].tap()
        wait(text("还没有跑过 TQ")); back()
        // 自定义：跑完，中途返回
        app.swipeUp(); sleep(1)
        button("运行 更新系统").tap(); wait(app.buttons["停止"]); sleep(2); shot("36-running"); back(); sleep(1); shot("37-grid-running")
        button("查看 更新系统").tap(); wait(text("已跑完，输出在下面")); wait(text("all done")); shot("38-done"); back(); shot("39-grid-done")
        // 停止
        button("运行 长任务").tap(); wait(app.buttons["停止"]); sleep(3); app.buttons["停止"].tap()
        wait(text("已停止")); shot("40-stopped"); back()
        // 出错
        button("运行 会出错").tap(); wait(text("退出码 3")); shot("41-failed"); back()
        // 新加一个
        app.swipeUp()
        app.buttons["＋ 添加自己的脚本"].tap(); wait(app.buttons["保存"])
        app.buttons["保存"].tap(); wait(text("还没填名字"))
        app.textFields.firstMatch.tap(); app.textFields.firstMatch.typeText("mine")
        app.textViews.firstMatch.tap(); app.textViews.firstMatch.typeText("echo \"a -- b\" '$HOME'\necho $((20+3))")
        shot("42-form"); app.buttons["保存"].tap(); sleep(1); app.swipeUp()
        button("运行 mine").tap(); wait(text("已跑完")); wait(text("a -- b $HOME")); wait(text("23")); shot("43-mine"); back()
        // 编辑、删除
        app.buttons.matching(identifier: "编辑").allElementsBoundByIndex.last?.tap(); wait(app.buttons["删除这个脚本"]); app.swipeUp()
        app.buttons["删除这个脚本"].tap(); wait(app.alerts.buttons["删除"]); app.alerts.buttons["删除"].tap(); sleep(1)
        XCTAssertFalse(button("运行 mine").exists)
        // 舞台、清单里也能点
        app.swipeDown(); app.swipeDown()
        look("清单", nil); closeSheet()
        button("查看 融合怪").tap(); wait(text("还没有跑过融合怪")); back()
        look("舞台", nil); closeSheet()
        app.buttons["融合怪"].tap(); sleep(1); shot("44-stage-2")
        button("查看 融合怪").tap(); wait(text("还没有跑过融合怪")); back()
        // 调优页
        app.buttons["调优"].tap(); sleep(1); button("打开 调优").tap(); wait(app.buttons["基础调优"]); shot("45-tune")
        app.buttons["基础调优"].tap(); wait(app.alerts.buttons["取消"]); shot("46-tune-confirm"); app.alerts.buttons["取消"].tap()
    }
}
