import CoreGraphics
import Foundation

public struct ColorResource: Hashable, Sendable {
  public let name: String
  public let bundle: Bundle
  public init(name: String, bundle: Bundle) {
    self.name = name
    self.bundle = bundle
  }
}

public struct ImageResource: Hashable, Sendable {
  public let name: String
  public let bundle: Bundle
  public init(name: String, bundle: Bundle) {
    self.name = name
    self.bundle = bundle
  }
}

public enum PreviewLayout: Sendable {
  case device
  case sizeThatFits
  case fixed(width: CGFloat, height: CGFloat)
}

public struct Preview: Sendable {
  public struct ViewTraits: Sendable {}
}

public struct PreviewTrait<T>: Sendable {}

@resultBuilder
public struct PreviewBodyBuilder<T> {
  public static func buildBlock(_ value: T) -> T { value }
}

@resultBuilder
public struct PreviewMacroBodyBuilder<T> {
  public static func buildBlock(_ value: T) -> T { value }
}

