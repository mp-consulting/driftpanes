import CoreGraphics
import DriftCore
import Testing

struct MasonryTests {
    @Test func neighborsStayTogetherAndColumnsLow() {
        let result = Masonry.places(heights: [100, 40, 60, 30], width: 100, in: 215, spacing: 10)
        #expect(result.origins == [CGPoint(x: 0, y: 0), CGPoint(x: 110, y: 0), CGPoint(x: 110, y: 50), CGPoint(x: 110, y: 120)]
            || result.origins == [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 110), CGPoint(x: 110, y: 0), CGPoint(x: 110, y: 70)])
        #expect(result.size == CGSize(width: 210, height: 150))
        for columns in 1...6 {
            let origins = Masonry.places(heights: [30, 100, 20, 50, 80, 10, 40], width: 100, in: CGFloat(columns) * 110, spacing: 10).origins
            #expect(origins.map(\.x) == origins.map(\.x).sorted() && Set(origins.map(\.x)).count == columns)
        }
    }

    @Test func allColumnsAreUsed() {
        #expect(Masonry.places(heights: [30, 30, 100], width: 100, in: 320, spacing: 10).origins.map(\.x) == [0, 110, 220])
    }

    @Test func thereIsAlwaysAColumnAndNeverAnEmptyOne() {
        #expect(Masonry.places(heights: [50, 50], width: 100, in: 20, spacing: 10).origins == [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 60)])
        #expect(Masonry.places(heights: [50, 50], width: 100, in: .infinity, spacing: 10).size == CGSize(width: 210, height: 50))
        #expect(Masonry.places(heights: [], width: 100, in: 500, spacing: 10).size.height == 0)
    }

    @Test func extremeShapesAreLimited() {
        #expect(Masonry.ratio(of: CGSize(width: 200, height: 100)) == 0.5)
        #expect(Masonry.ratio(of: CGSize(width: 100, height: 2000)) == 1.6)
        #expect(Masonry.ratio(of: CGSize(width: 2000, height: 10)) == 0.25)
        #expect(Masonry.ratio(of: .zero) == ThumbnailSize.ratio)
        #expect(Masonry.ratio(of: CGSize(width: CGFloat.infinity, height: .infinity)) == ThumbnailSize.ratio)
    }
}
