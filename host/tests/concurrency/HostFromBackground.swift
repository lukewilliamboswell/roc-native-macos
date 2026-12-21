import Dispatch

func callHostFromBackground(_ host: Host) {
    DispatchQueue.global().async {
        // expected-error: call to main actor-isolated instance method 'send(_:_:_:as:sheetID:popoverDismissalID:windowEvent:order:)'
        host.send(1, 1, [])
    }
}
