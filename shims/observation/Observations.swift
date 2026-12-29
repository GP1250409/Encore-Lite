//===----------------------------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2025 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
//
//===----------------------------------------------------------------------===//

// Observations of iOS 26, built inside Encore's iOS 16 Observation module over withObservationTracking and _ManagedCriticalState.

import _Concurrency

public struct Observations<Element: Sendable, Failure: Error>: AsyncSequence, Sendable {
  public enum Iteration: Sendable {
    case next(Element)
    case finish
  }

  struct State {
    enum Continuation {
      case cancelled
      case active(UnsafeContinuation<Void, Never>)
      func resume() {
        switch self {
        case .cancelled: break
        case .active(let continuation): continuation.resume()
        }
      }
    }
    var id = 0
    var continuations: [Int: Continuation] = [:]
    var dirty = false

    static func generation(_ state: _ManagedCriticalState<State>) -> Int {
      state.withCriticalRegion { state in
        defer { state.id &+= 1 }
        return state.id
      }
    }

    static func cancel(_ state: _ManagedCriticalState<State>, id: Int) {
      state.withCriticalRegion { state in
        guard let continuation = state.continuations.removeValue(forKey: id) else {
          state.continuations[id] = .cancelled
          return nil as Continuation?
        }
        return continuation
      }?.resume()
    }

    static func emitWillChange(_ state: _ManagedCriticalState<State>) {
      let continuations = state.withCriticalRegion { state in
        if state.continuations.count == 0 {
          state.dirty = true
        }
        defer {
          state.continuations.removeAll()
        }
        return state.continuations.values
      }
      for continuation in continuations {
        continuation.resume()
      }
    }

    static func willChange(isolation iterationIsolation: isolated (any Actor)? = #isolation, state: _ManagedCriticalState<State>, id: Int) async {
      return await withUnsafeContinuation { continuation in
        state.withCriticalRegion { state in
          defer { state.dirty = false }
          switch state.continuations[id] {
          case .cancelled:
            return continuation as UnsafeContinuation<Void, Never>?
          case .active:
            fatalError("Iterator incorrectly shared across task isolations")
          case .none:
            if state.dirty {
              return continuation
            } else {
              state.continuations[id] = .active(continuation)
              return nil
            }
          }
        }?.resume()
      }
    }
  }

  enum Emit {
    case iteration(@isolated(any) @Sendable () throws(Failure) -> Iteration)
    case element(@isolated(any) @Sendable () throws(Failure) -> Element)

    var isolation: (any Actor)? {
      switch self {
      case .iteration(let closure): closure.isolation
      case .element(let closure): closure.isolation
      }
    }
  }

  let state: _ManagedCriticalState<State>
  let emit: Emit

  internal init(emit: Emit) {
    self.emit = emit
    self.state = _ManagedCriticalState(State())
  }

  public init(
    @_inheritActorContext _ emit: @escaping @isolated(any) @Sendable () throws(Failure) -> Element
  ) {
    self.init(emit: .element(emit))
  }

  public static func untilFinished(
    @_inheritActorContext _ emit: @escaping @isolated(any) @Sendable () throws(Failure) -> Iteration
  ) -> Observations<Element, Failure> {
    .init(emit: .iteration(emit))
  }

  public struct Iterator: AsyncIteratorProtocol {
    var state: _ManagedCriticalState<State>?
    let emit: Emit
    var started = false

    fileprivate static func trackEmission(isolation trackingIsolation: isolated (any Actor)?, state: _ManagedCriticalState<State>, emit: Emit) throws(Failure) -> Iteration {
      let result = withObservationTracking { () -> Result<Observations<Element, Failure>.Iteration, Failure> in
        do {
          switch emit {
          case .element(let element):
            let extracted: () throws(Failure) -> Element = element
            return .success(try Iteration.next(extracted()))
          case .iteration(let iteration):
            let extracted: () throws(Failure) -> Iteration = iteration
            return .success(try extracted())
          }
        } catch {
          return .failure(error as! Failure)
        }
      } onChange: { [state] in
        State.emitWillChange(state)
      }
      switch result {
      case .success(let value): return value
      case .failure(let failure): throw failure
      }
    }

    fileprivate mutating func terminate(throwing failure: Failure? = nil, id: Int) throws(Failure) -> Element? {
      state?.withCriticalRegion { state in
        state.continuations.removeValue(forKey: id)
      }?.resume()
      state = nil
      if let failure {
        throw failure
      } else {
        return nil
      }
    }

    fileprivate mutating func trackEmission(isolation iterationIsolation: isolated (any Actor)?, state: _ManagedCriticalState<State>, id: Int) async throws(Failure) -> Element? {
      guard !Task.isCancelled else {
        return try terminate(id: id)
      }
      switch try await Iterator.trackEmission(isolation: emit.isolation, state: state, emit: emit) {
      case .finish: return try terminate(id: id)
      case .next(let element): return element
      }
    }

    public mutating func next(isolation iterationIsolation: isolated (any Actor)? = #isolation) async throws(Failure) -> Element? {
      guard let state else { return nil }
      let id = State.generation(state)
      do {
        if !started {
          started = true
          return try await trackEmission(isolation: iterationIsolation, state: state, id: id)
        } else {
          await withTaskCancellationHandler(operation: {
            await State.willChange(isolation: iterationIsolation, state: state, id: id)
          }, onCancel: {
            State.cancel(state, id: id)
          })
          return try await trackEmission(isolation: iterationIsolation, state: state, id: id)
        }
      } catch {
        return try terminate(throwing: error, id: id)
      }
    }
  }

  public func makeAsyncIterator() -> Iterator {
    Iterator(state: state, emit: emit)
  }
}
