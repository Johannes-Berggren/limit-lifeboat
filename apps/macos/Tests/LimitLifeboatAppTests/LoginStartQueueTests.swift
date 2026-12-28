import LimitLifeboatAppWorkflows
import LimitLifeboatCore
import XCTest

@MainActor
final class LoginStartQueueTests: XCTestCase {
    private func request(_ profileID: UUID = UUID(), activate: Bool = false) -> LoginStartQueue.Request {
        .init(profileID: profileID, activateAfterLogin: activate, notifiesOnLaunchFailure: false)
    }

    /// Opening the menu refreshes usage, and Renew was clicked while that
    /// refresh still owned Claude. The click has to survive it.
    func testClickDuringARefreshStartsOnceTheProviderIsFree() async {
        let queue = LoginStartQueue(wait: BusyProviderWait(pollInterval: .milliseconds(1)))
        let renew = request()
        let owner = UUID()
        var attempts = 0
        var started: [(LoginStartQueue.Request, UUID?)] = []
        let done = expectation(description: "started")

        queue.enqueue(renew, for: .claude, acquire: {
            attempts += 1
            return attempts < 4 ? nil : owner
        }, start: {
            started.append(($0, $1))
            done.fulfill()
        })
        XCTAssertTrue(queue.isWaiting(for: .claude))
        XCTAssertFalse(queue.isWaiting(for: .codex))
        XCTAssertTrue(started.isEmpty)

        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(attempts, 4)
        XCTAssertEqual(started.count, 1)
        XCTAssertEqual(started.first?.0, renew)
        XCTAssertEqual(started.first?.1, owner)
        XCTAssertFalse(queue.isWaiting(for: .claude))
    }

    func testANewerClickReplacesTheWaitingOne() async {
        let queue = LoginStartQueue(wait: BusyProviderWait(pollInterval: .milliseconds(1)))
        let second = request(activate: true)
        var isFree = false
        var started: [LoginStartQueue.Request] = []
        let done = expectation(description: "started")
        let enqueue = { (request: LoginStartQueue.Request) in
            queue.enqueue(request, for: .claude, acquire: { isFree ? UUID() : nil }, start: { request, _ in
                started.append(request)
                done.fulfill()
            })
        }

        enqueue(request())
        enqueue(second)
        isFree = true

        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(started, [second])
    }

    /// The user has to hear about it when the provider never becomes free.
    func testGivesUpWithoutAnOwner() async {
        let queue = LoginStartQueue(wait: BusyProviderWait(pollInterval: .milliseconds(1), maximumAttempts: 3))
        var attempts = 0
        let done = expectation(description: "gave up")

        queue.enqueue(request(), for: .claude, acquire: {
            attempts += 1
            return nil
        }, start: { _, owner in
            XCTAssertNil(owner)
            done.fulfill()
        })

        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(attempts, 3)
        XCTAssertFalse(queue.isWaiting(for: .claude))
    }

    /// A cancelled wait must not take the provider: nobody would release it.
    func testCancellingNeverTakesTheProvider() async throws {
        let queue = LoginStartQueue(wait: BusyProviderWait(pollInterval: .milliseconds(1)))
        queue.enqueue(request(), for: .claude, acquire: {
            XCTFail("took the provider after being cancelled")
            return UUID()
        }, start: { _, _ in XCTFail("started after being cancelled") })

        queue.cancelAll()

        XCTAssertFalse(queue.isWaiting(for: .claude))
        try await Task.sleep(for: .milliseconds(50))
    }
}
