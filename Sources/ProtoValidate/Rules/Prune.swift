/// Leaves out what has nothing to check: nested messages of types with no rules, however deep,
/// then fields, items, keys and values left with nothing.
func prune(_ plans: Plans) -> Plans {
  let messages = plans.messages
  var live = Set(messages.indices.filter { isDirect(messages[$0]) })
  // The types that embed a live type are live too.
  var changed = true
  while changed {
    changed = false
    for index in messages.indices where !live.contains(index) {
      if embeddedPlans(messages[index]).contains(where: live.contains) {
        live.insert(index)
        changed = true
      }
    }
  }
  return Plans(messages: messages.map { pruneMessage($0, live) })
}

/// Whether a plan checks something itself, rather than through the types it embeds.
private func isDirect(_ plan: MessagePlan) -> Bool {
  plan.error != nil || !plan.cel.isEmpty || !plan.oneofs.isEmpty
    || plan.fields.contains { $0.error != nil || $0.required || isDirect($0.value) }
}

private func isDirect(_ value: ValuePlan) -> Bool {
  (value.rules + value.nested).contains { evaluation in
    switch evaluation {
    case .embedded: false
    case .items(_, _, let items): isDirect(items)
    case .pairs(_, _, _, _, let keys, let values): isDirect(keys) || isDirect(values)
    default: true
    }
  }
}

private func embeddedPlans(_ plan: MessagePlan) -> [Int] {
  plan.fields.flatMap { embeddedPlans($0.value) }
}

private func embeddedPlans(_ value: ValuePlan) -> [Int] {
  (value.rules + value.nested).flatMap { evaluation -> [Int] in
    switch evaluation {
    case .embedded(_, let plan): [plan]
    case .items(_, _, let items): embeddedPlans(items)
    case .pairs(_, _, _, _, let keys, let values): embeddedPlans(keys) + embeddedPlans(values)
    default: []
    }
  }
}

private func pruneMessage(_ plan: MessagePlan, _ live: Set<Int>) -> MessagePlan {
  var plan = plan
  plan.fields = plan.fields.compactMap { field in
    var field = field
    field.value = pruneValue(field.value, live)
    guard field.ignore != .always,
      field.error != nil || field.required || !field.value.isEmpty
    else { return nil }
    return field
  }
  return plan
}

private func pruneValue(_ value: ValuePlan, _ live: Set<Int>) -> ValuePlan {
  var value = value
  value.rules = pruneEvaluations(value.rules, live)
  value.nested = pruneEvaluations(value.nested, live)
  return value
}

private func pruneEvaluations(_ evaluations: [Evaluation], _ live: Set<Int>) -> [Evaluation] {
  evaluations.compactMap { evaluation in
    switch evaluation {
    case .embedded(_, let plan):
      return live.contains(plan) ? evaluation : nil
    case .items(let element, let prefix, let items):
      let pruned = pruneValue(items, live)
      return pruned.isEmpty ? nil : .items(element: element, prefix: prefix, pruned)
    case .pairs(let element, let prefix, let keyType, let valueType, let keys, let values):
      let prunedKeys = pruneValue(keys, live)
      let prunedValues = pruneValue(values, live)
      if prunedKeys.isEmpty && prunedValues.isEmpty {
        return nil
      }
      return .pairs(
        element: element, prefix: prefix, keyType: keyType, valueType: valueType, keys: prunedKeys,
        values: prunedValues)
    default:
      return evaluation
    }
  }
}
