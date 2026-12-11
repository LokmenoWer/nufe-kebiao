export function mergeLoginResult(current, next) {
  if (current && next?.need === "qr" && current.flow_id === next.flow_id) {
    return { ...current, ...next, qr_image: next.qr_image ?? current.qr_image };
  }
  return next;
}
