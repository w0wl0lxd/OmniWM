// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

struct ScratchpadState {
    private(set) var membersBySlot: [ScratchpadIndex: [WindowToken]] = [:]
    private var slotByToken: [WindowToken: ScratchpadIndex] = [:]
    private(set) var revealedIndex: ScratchpadIndex?

    func slot(for token: WindowToken) -> ScratchpadIndex? {
        slotByToken[token]
    }

    mutating func assign(_ token: WindowToken, to index: ScratchpadIndex?) {
        if let existingSlot = slotByToken[token] {
            guard existingSlot != index else { return }
            if var members = membersBySlot[existingSlot] {
                members.removeAll { $0 == token }
                membersBySlot[existingSlot] = members.isEmpty ? nil : members
            }
            slotByToken.removeValue(forKey: token)
        }
        if let index {
            membersBySlot[index, default: []].append(token)
            slotByToken[token] = index
        }
        if let revealed = revealedIndex, membersBySlot[revealed] == nil {
            revealedIndex = nil
        }
    }

    mutating func rekey(from oldToken: WindowToken, to newToken: WindowToken) {
        guard oldToken != newToken else { return }
        guard let slot = slotByToken.removeValue(forKey: oldToken),
              var members = membersBySlot[slot],
              let position = members.firstIndex(of: oldToken)
        else { return }
        if let existingNewSlot = slotByToken[newToken] {
            if existingNewSlot == slot {
                members.remove(at: position)
                membersBySlot[slot] = members.isEmpty ? nil : members
                if let revealed = revealedIndex, membersBySlot[revealed] == nil {
                    revealedIndex = nil
                }
                return
            }
            members[position] = newToken
            membersBySlot[slot] = members
            if var existingMembers = membersBySlot[existingNewSlot] {
                existingMembers.removeAll { $0 == newToken }
                membersBySlot[existingNewSlot] = existingMembers.isEmpty ? nil : existingMembers
            }
            slotByToken[newToken] = slot
            if let revealed = revealedIndex, membersBySlot[revealed] == nil {
                revealedIndex = nil
            }
            return
        }
        members[position] = newToken
        membersBySlot[slot] = members
        slotByToken[newToken] = slot
    }

    mutating func reveal(_ index: ScratchpadIndex?) {
        revealedIndex = index.flatMap { membersBySlot[$0] == nil ? nil : $0 }
    }
}
