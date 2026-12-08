/** ⟳ whole-app rotation toggle (DESIGN §6.27): state lives in lib/orientation. */
import { useEffect, useState } from "react";
import { effectiveRotation, subscribeRotation, toggleRotation, type Rotation } from "../lib/orientation";

export function RotateToggle() {
  const [r, setR] = useState<Rotation>(effectiveRotation);
  useEffect(() => subscribeRotation(setR), []);
  const rotated = r === 90;
  return (
    <button className="rotate-toggle" data-rotate-toggle
      onClick={toggleRotation}
      aria-pressed={rotated}
      aria-label={rotated ? "Unrotate app (back to landscape)" : "Rotate app 90 degrees"}
      title={rotated ? "App is rotated 90° — click to unrotate" : "Rotate app 90° (tablet orientations follow the device)"}>⟳</button>
  );
}