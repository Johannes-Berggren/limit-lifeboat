import LimitLifeboatAppWorkflows
import XCTest

@MainActor
final class BusyProviderWaitTests: XCTestCase {
    private let owner = UUID()

    private func wait(attempts: Int = 1_000) -> BusyProviderWait {
        BusyProviderWait(pollInterval: .milliseconds(1), maximumAttempts: attempts)
    }

    func testAFreeProviderIsTakenAtOnce() async {
        // A minute between attempts: the first one must not wait for it.
        let wait = BusyProviderWait(pollInterval: .seconds(60))
        let started = ContinuousClock.now
        let outcome = await wait(acquire: { self.owner })
        XCTAssertEqual(outcome, .acquired(owner))
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(10))
    }

    /// Opening the menu refreshes usage, and Switch was clicked meanwhile.
    func testWaitsUntilTheRefreshLetsGo() async {
        var attempts = 0
        let outcome = await wait()(acquire: {
            attempts += 1
            return attempts < 4 ? nil : self.owner
        })
        XCTAssertEqual(outcome, .acquired(owner))
        XCTAssertEqual(attempts, 4)
    }

    /// A sign-in takes minutes, also when it starts during the wait.
    func testStopsWhenASignInOpensMeanwhile() async {
        var checks = 0
        var attempts = 0
        let outcome = await wait()(
            unless: {
                checks += 1
                return checks == 3
            },
            acquire: {
                attempts += 1
                return nil
            }
        )
        XCTAssertEqual(outcome, .blocked)
        XCTAssertEqual(attempts, 2)
    }

    func testTimesOut() async {
        var attempts = 0
        let outcome = await wait(attempts: 3)(acquire: {
            attempts += 1
            return nil
        })
        XCTAssertEqual(outcome, .timedOut)
        XCTAssertEqual(attempts, 3)
    }

    /// Nobody would release a provider taken by a cancelled wait.
    func testCancelledWaitNeverTakesTheProvider() async {
        let wait = wait()
        var isFree = false
        var wasTaken = false
        let task = Task { @MainActor in
            await wait(acquire: {
                guard isFree else { return nil }
                wasTaken = true
                return UUID()
            })
        }
        await Task.yield()
        task.cancel()
        isFree = true
        let outcome = await task.value
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertFalse(wasTaken)
    }
}
