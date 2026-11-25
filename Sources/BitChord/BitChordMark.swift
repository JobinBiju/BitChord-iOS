// GPL-3.0. Vector path from BitChord sharedUi ic_logo.xml.
import SwiftUI

struct BitChordMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 6.73729, y: 316.937))
        path.addCurve(to: CGPoint(x: 72.4033, y: 300.174), control1: CGPoint(x: 20.201, y: 294.159), control2: CGPoint(x: 49.6986, y: 286.649))
        path.addLine(to: CGPoint(x: 72.4277, y: 300.174))
        path.addCurve(to: CGPoint(x: 667.823, y: 359.439), control1: CGPoint(x: 237.603, y: 398.282), control2: CGPoint(x: 510.121, y: 407.302))
        path.addCurve(to: CGPoint(x: 727.602, y: 391.378), control1: CGPoint(x: 693.147, y: 351.759), control2: CGPoint(x: 719.927, y: 366.055))
        path.addCurve(to: CGPoint(x: 695.649, y: 451.176), control1: CGPoint(x: 735.276, y: 416.715), control2: CGPoint(x: 720.992, y: 443.477))
        path.addCurve(to: CGPoint(x: 23.5058, y: 382.622), control1: CGPoint(x: 514.618, y: 506.132), control2: CGPoint(x: 213.674, y: 495.514))
        path.addCurve(to: CGPoint(x: 6.73729, y: 316.937), control1: CGPoint(x: 0.678772, y: 369.103), control2: CGPoint(x: -6.78757, y: 339.685))
        path.closeSubpath()
        path.move(to: CGPoint(x: 77.8135, y: 154.865))
        path.addCurve(to: CGPoint(x: 132.77, y: 141.676), control1: CGPoint(x: 89.38, y: 136.046), control2: CGPoint(x: 113.982, y: 130.11))
        path.addCurve(to: CGPoint(x: 643.46, y: 201.43), control1: CGPoint(x: 270.528, y: 226.369), control2: CGPoint(x: 480.519, y: 250.891))
        path.addCurve(to: CGPoint(x: 693.324, y: 228.052), control1: CGPoint(x: 664.592, y: 195.047), control2: CGPoint(x: 686.911, y: 206.957))
        path.addCurve(to: CGPoint(x: 666.679, y: 277.886), control1: CGPoint(x: 699.689, y: 249.184), control2: CGPoint(x: 687.774, y: 271.46))
        path.addCurve(to: CGPoint(x: 90.9707, y: 209.79), control1: CGPoint(x: 480.555, y: 334.36), control2: CGPoint(x: 249.169, y: 307.004))
        path.addCurve(to: CGPoint(x: 77.8135, y: 154.865), control1: CGPoint(x: 72.1827, y: 198.224), control2: CGPoint(x: 66.247, y: 173.628))
        path.closeSubpath()
        path.move(to: CGPoint(x: 140.542, y: 15.3012))
        path.addCurve(to: CGPoint(x: 184.482, y: 4.71335), control1: CGPoint(x: 149.722, y: 0.246392), control2: CGPoint(x: 169.428, y: -4.52761))
        path.addCurve(to: CGPoint(x: 634.684, y: 54.101), control1: CGPoint(x: 304.811, y: 78.2128), control2: CGPoint(x: 456.29, y: 94.8593))
        path.addCurve(to: CGPoint(x: 672.927, y: 78.1518), control1: CGPoint(x: 651.874, y: 50.1843), control2: CGPoint(x: 669.01, y: 60.9551))
        path.addCurve(to: CGPoint(x: 648.9, y: 116.401), control1: CGPoint(x: 676.862, y: 95.3486), control2: CGPoint(x: 666.134, y: 112.484))
        path.addCurve(to: CGPoint(x: 151.129, y: 59.2417), control1: CGPoint(x: 453.677, y: 161.021), control2: CGPoint(x: 286.219, y: 141.799))
        path.addCurve(to: CGPoint(x: 140.542, y: 15.3012), control1: CGPoint(x: 136.074, y: 50.0006), control2: CGPoint(x: 131.301, y: 30.3561))
        path.closeSubpath()
        return path.applying(CGAffineTransform(scaleX: rect.width / 730, y: rect.height / 484))
    }
}
