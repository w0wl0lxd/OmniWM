// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Dispatch
import Foundation

struct AppAXWindowRebindCommitOperation: Sendable {
    private struct Destination {
        let subscription: AppAXWindowSubscription?
    }

    let oldWindow: AXWindowRef
    let newWindow: AXWindowRef
    let binding: AppAXWindowRebindBinding
    let retireOldWindowState: Bool
    let state: AppAXWindowOperationState

    func perform(job: RunLoopJob) throws -> Bool {
        guard let observer = state.axObserver.valueIfExists else { throw CancellationError() }
        var additionalUnpublishedSubscriptions: [AppAXWindowSubscription] = []
        var removedSourceSubscription: AppAXWindowSubscription?
        var committedCache = false
        defer {
            if !committedCache, let observer {
                AppAXContext.cleanUpUnpublishedWindowRebind(
                    binding,
                    additionalSubscriptions: additionalUnpublishedSubscriptions,
                    observer: observer,
                    subscribedWindows: state.subscribedWindows,
                    pendingNotificationRemovals: state.pendingNotificationRemovals
                )
                if let removedSourceSubscription {
                    restoreUncommittedSourceSubscription(removedSourceSubscription, observer: observer)
                }
            }
        }
        guard try validateDestination(observer: observer, job: job),
              let destination = try prepareSubscription(
                  observer: observer,
                  additionalUnpublishedSubscriptions: &additionalUnpublishedSubscriptions,
                  removedSourceSubscription: &removedSourceSubscription,
                  job: job
              )
        else { return false }

        let cleanup = try AppAXContext.commitWindowRebindCache(
            commit: AppAXWindowRebindCommit(
                oldWindow: oldWindow,
                newWindow: newWindow,
                destinationSubscription: destination.subscription,
                retireOldWindowState: retireOldWindowState,
                binding: binding
            ),
            windows: state.windows,
            subscribedWindows: state.subscribedWindows,
            job: job
        )
        committedCache = true
        try drainCleanupSubscriptions(cleanup.subscriptions, observer: observer, job: job)
        return true
    }

    private func drainCleanupSubscriptions(
        _ subscriptions: [AppAXWindowSubscription],
        observer: AXObserver?,
        job: RunLoopJob
    ) throws {
        for subscription in subscriptions {
            AppAXContext.stageSubscriptionRemoval(
                subscription,
                in: state.pendingNotificationRemovals,
                observerKey: observer.map(axCallbackObserverKey)
            )
        }
        if let observer {
            try AppAXContext.drainPendingNotificationRemovals(
                state.pendingNotificationRemovals,
                observer: observer,
                checkCancellation: { try job.checkCancellation() }
            )
        }
    }

    private func validateDestination(observer: AXObserver?, job: RunLoopJob) throws -> Bool {
        guard try validatePendingLifecycleRemovals(observer: observer, job: job) else { return false }
        guard let windows = state.windows.valueIfExists,
              let subscribedWindows = state.subscribedWindows.valueIfExists
        else { throw CancellationError() }
        guard AppAXContext.sameElement(windows[newWindow.windowId], binding.destinationWindowElement),
              AppAXContext.sameSubscription(subscribedWindows[newWindow.windowId], binding.destinationSubscription)
        else { return false }
        let permittedSourceWindowId = binding.requiresRetag ? oldWindow.windowId : nil
        return !AppAXContext.hasConflictingWindowIdentity(
            for: newWindow.element,
            destinationWindowId: newWindow.windowId,
            permittedSourceWindowId: permittedSourceWindowId,
            windows: windows,
            subscriptions: subscribedWindows
        )
    }

    private func validatePendingLifecycleRemovals(observer: AXObserver?, job: RunLoopJob) throws -> Bool {
        if binding.hasLifecycleObserver {
            guard observer != nil, try !hasPendingRemovalForDestination() else { return false }
        }
        if let observer {
            try AppAXContext.drainPendingNotificationRemovals(
                state.pendingNotificationRemovals,
                observer: observer,
                checkCancellation: { try job.checkCancellation() }
            )
        }
        if binding.hasLifecycleObserver {
            return try !hasPendingRemovalForDestination()
        }
        return true
    }

    private func hasPendingRemovalForDestination() throws -> Bool {
        guard let pendingRemovals = state.pendingNotificationRemovals.valueIfExists else {
            throw CancellationError()
        }
        return AppAXContext.hasPendingNotificationRemoval(for: newWindow.element, in: pendingRemovals)
    }

    private func prepareSubscription(
        observer: AXObserver?,
        additionalUnpublishedSubscriptions: inout [AppAXWindowSubscription],
        removedSourceSubscription: inout AppAXWindowSubscription?,
        job: RunLoopJob
    ) throws -> Destination? {
        let destinationSubscription: AppAXWindowSubscription?
        if binding.hasLifecycleObserver {
            guard let observer else { return nil }
            guard try retagSourceIfNeeded(
                observer: observer,
                removedSourceSubscription: &removedSourceSubscription,
                job: job
            ) else { return nil }
            let installation = try AppAXContext.addWindowNotifications(
                observer: observer,
                window: newWindow,
                ownedSubscription: nil,
                alreadyRegisteredPolicy: .adopt,
                checkCancellation: {
                    try job.checkCancellation()
                },
                recordPendingRemovals: {
                    AppAXContext
                        .appendPendingNotificationRemovals(
                            $0,
                            to: state.pendingNotificationRemovals,
                            observerKey: axCallbackObserverKey(
                                observer
                            )
                        )
                }
            )
            AppAXContext.appendPendingNotificationRemovals(
                installation.pendingRemovals,
                to: state.pendingNotificationRemovals,
                observerKey: axCallbackObserverKey(observer)
            )
            guard let subscription = installation.subscription else { return nil }
            destinationSubscription = subscription
            if !installation.newlyInstalled.isEmpty {
                var installed = subscription
                installed.notifications = installation.newlyInstalled
                additionalUnpublishedSubscriptions.append(installed)
            }
        } else {
            destinationSubscription = nil
        }

        return Destination(subscription: destinationSubscription)
    }

    private func retagSourceIfNeeded(
        observer: AXObserver,
        removedSourceSubscription: inout AppAXWindowSubscription?,
        job: RunLoopJob
    ) throws -> Bool {
        if binding.requiresRetag {
            guard let subscribedWindows = state.subscribedWindows.valueIfExists else {
                throw CancellationError()
            }
            let sourceSubscription = AppAXContext.ownedSubscription(
                for: newWindow.element,
                windowId: oldWindow.windowId,
                in: subscribedWindows
            )
            guard let sourceSubscription,
                  sourceSubscription.windowId == oldWindow.windowId
            else {
                return false
            }
            AppAXContext.stageSubscriptionRemoval(
                sourceSubscription,
                in: state.pendingNotificationRemovals,
                observerKey: axCallbackObserverKey(observer)
            )
            state.subscribedWindows[sourceSubscription.windowId] = nil
            removedSourceSubscription = sourceSubscription
            try AppAXContext.drainPendingNotificationRemovals(
                state.pendingNotificationRemovals,
                observer: observer,
                checkCancellation: { try job.checkCancellation() }
            )
            guard let pendingRemovals = state.pendingNotificationRemovals.valueIfExists else {
                throw CancellationError()
            }
            guard !AppAXContext.hasPendingNotificationRemoval(
                for: newWindow.element,
                in: pendingRemovals
            ) else {
                return false
            }
        }
        return true
    }

    private func restoreUncommittedSourceSubscription(
        _ sourceSubscription: AppAXWindowSubscription,
        observer: AXObserver
    ) {
        guard let windows = state.windows.valueIfExists,
              let subscribedWindows = state.subscribedWindows.valueIfExists,
              let currentElement = windows[sourceSubscription.windowId],
              CFEqual(currentElement, sourceSubscription.element),
              subscribedWindows[sourceSubscription.windowId] == nil
        else {
            return
        }
        try? AppAXContext.drainPendingNotificationRemovals(
            state.pendingNotificationRemovals,
            observer: observer,
            checkCancellation: {}
        )
        guard let pendingRemovals = state.pendingNotificationRemovals.valueIfExists,
              !AppAXContext.hasPendingNotificationRemoval(
                  for: sourceSubscription.element,
                  in: pendingRemovals
              )
        else {
            return
        }
        let observerKey = axCallbackObserverKey(observer)
        guard let installation = try? AppAXContext.addWindowNotifications(
            observer: observer,
            window: AXWindowRef(element: sourceSubscription.element, windowId: sourceSubscription.windowId),
            ownedSubscription: nil,
            alreadyRegisteredPolicy: .replace,
            checkCancellation: {},
            recordPendingRemovals: {
                AppAXContext.appendPendingNotificationRemovals(
                    $0,
                    to: state.pendingNotificationRemovals,
                    observerKey: observerKey
                )
            }
        ) else {
            return
        }
        AppAXContext.appendPendingNotificationRemovals(
            installation.pendingRemovals,
            to: state.pendingNotificationRemovals,
            observerKey: observerKey
        )
        guard let restored = installation.subscription,
              state.subscribedWindows.valueIfExists != nil
        else {
            return
        }
        state.subscribedWindows[sourceSubscription.windowId] = restored
    }
}
