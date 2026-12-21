import { Ask } from "@/components/home-page-components/ask";
import { LandingHero } from "@/components/home-page-components/landing-hero";
import { Manifesto } from "@/components/home-page-components/manifesto";
import { Mind } from "@/components/home-page-components/mind";
import { Rhythm } from "@/components/home-page-components/rhythm";
import { LandingShowcase } from "@/components/home-page-components/landing-showcase";
import { Tasks } from "@/components/home-page-components/tasks";
import { CursorDot } from "./cursor-dot";
import { Collection } from "./collection";
import { MoveForward } from "./move-forward";
import { Closing } from "./closing";
import { SiteFooter } from "./site-footer";

export function LandingPage() {
  return (
    <div className="min-h-dvh overflow-x-clip bg-page text-ink">
      <CursorDot/>
      <LandingHero />
      <LandingShowcase />
      <Manifesto />
      <Mind />
      <Rhythm />
      <Tasks />
      <Ask />
      <Collection/>
      <MoveForward/>
      <Closing/>
      <SiteFooter/>
    </div>
  );
}