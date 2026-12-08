import Foundation
import UniformTypeIdentifiers

/// Gives the type group of a file with the extension `ext`.
///
/// `ext` is case-insensitive. An extension with no known type gives `.other`.
public func typeGroup(forExtension ext: String) -> TypeGroup {
  guard let type = UTType(filenameExtension: ext.lowercased()) else { return .other }
  if type.conforms(to: .image) { return .image }
  if type.conforms(to: .video) || type.conforms(to: .movie) { return .video }
  if type.conforms(to: .audio) { return .audio }
  if type.conforms(to: .archive) { return .archive }
  if type.conforms(to: .text) || type.conforms(to: .pdf) { return .document }
  return .other
}