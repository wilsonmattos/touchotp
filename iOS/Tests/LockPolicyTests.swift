import Foundation

enum LockPolicyTests { @MainActor static func run() async {
    let t0 = Date(timeIntervalSince1970:1_000_000)
    await test("T-25 only a launch or a return from the background asks by itself") {
        var p = LockPolicy()
        try expect(p.moved(to:.active,isOpen:false,now:t0) == .unlock,"a launch did not ask")
        try expect(p.moved(to:.inactive,isOpen:false,now:t0) == .nothing,"inactive did something")
        try expect(p.moved(to:.active,isOpen:false,now:t0) == .nothing,"asked again after a cancel")
        _ = p.moved(to:.inactive,isOpen:true,now:t0)
        _ = p.moved(to:.background,isOpen:true,now:t0)
        _ = p.moved(to:.inactive,isOpen:false,now:t0)
        try expect(p.moved(to:.active,isOpen:false,now:t0) == .unlock,"a return did not ask")
        try expect(p.moved(to:.active,isOpen:false,now:t0) == .nothing,"asked twice")
    }
    await test("T-26 the background locks, whether open or not") {
        var p = LockPolicy()
        try expect(p.moved(to:.background,isOpen:true,now:t0) == .lock,"open stayed open")
        try expect(p.moved(to:.background,isOpen:false,now:t0) == .lock,"a running Face ID question was kept")
    }
    await test("T-28 inactive and active again never locks") {
        var p = LockPolicy()
        _ = p.moved(to:.active,isOpen:false,now:t0)
        p.touched(t0)
        try expect(p.moved(to:.inactive,isOpen:true,now:t0) == .nothing,"inactive locked")
        try expect(p.moved(to:.active,isOpen:true,now:t0+5) == .nothing,"active again locked or asked")
    }
    await test("T-29 covered at launch, when inactive and in the background") {
        var p = LockPolicy()
        try expect(p.covered,"not covered at launch")
        _ = p.moved(to:.active,isOpen:true,now:t0); try expect(!p.covered,"covered in front")
        _ = p.moved(to:.inactive,isOpen:true,now:t0); try expect(p.covered,"not covered when inactive")
        _ = p.moved(to:.active,isOpen:true,now:t0)
        _ = p.moved(to:.background,isOpen:true,now:t0); try expect(p.covered,"not covered in the background")
    }
    await test("T-31 locks at three minutes, not before, and counts from the last touch") {
        var p = LockPolicy()
        p.touched(t0)
        try expect(p.check(t0+179,isOpen:true) == .nothing,"locked too early")
        try expect(p.check(t0+180,isOpen:true) == .lock,"not locked after three minutes")
        try expect(p.check(t0+180,isOpen:false) == .nothing,"locked what was not open")
        p.touched(t0+170)
        try expect(p.check(t0+349,isOpen:true) == .nothing,"a touch did not count")
        try expect(p.check(t0-3600,isOpen:true) == .lock,"a clock set back kept it open")
    }
    await test("T-31 three minutes behind Control Center also locks") {
        var p = LockPolicy()
        _ = p.moved(to:.active,isOpen:false,now:t0)
        p.touched(t0)
        _ = p.moved(to:.inactive,isOpen:true,now:t0)
        try expect(p.moved(to:.active,isOpen:true,now:t0+200) == .lock,"still open")
    }
} }
