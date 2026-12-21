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
    <div className="landing-page min-h-dvh overflow-x-clip bg-page text-ink ">
      <CursorDot />
      <LandingHero />
      <LandingShowcase />

      <div className="hidden md:contents">
        <Manifesto />
      </div>
      <Mind />


      <div className="hidden md:contents">
        <Rhythm />
      </div>

      <Tasks />

        <Ask />
      <div className="hidden md:contents">
        <Collection />

        </div>
        <MoveForward />
          <Closing />

      <SiteFooter />
    </div>
  );
}