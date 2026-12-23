// Run via scripts/export-design-system.py after extracting the native LineIcon.
var paths = [String:String]()
for name in LineIcon.names.sorted() {
    let path = LineIcon(name:name).path(in:CGRect(x:0,y:0,width:16,height:16)).cgPath
    var d = ""
    path.applyWithBlock { pointer in
        let segment = pointer.pointee
        func p(_ n:Int) -> String {
            String(format:"%.4g %.4g",locale:Locale(identifier:"en_US_POSIX"),segment.points[n].x,segment.points[n].y)
        }
        switch segment.type {
        case .moveToPoint: d += "M"+p(0)
        case .addLineToPoint: d += "L"+p(0)
        case .addQuadCurveToPoint: d += "Q"+p(0)+" "+p(1)
        case .addCurveToPoint: d += "C"+p(0)+" "+p(1)+" "+p(2)
        case .closeSubpath:d += "Z"
        @unknown default:fatalError("Unknown path in LineIcon")
        }
    }
    paths[name] = d
}
print(String(data:try JSONSerialization.data(withJSONObject:paths,options:[.sortedKeys]),encoding:.utf8)!)
