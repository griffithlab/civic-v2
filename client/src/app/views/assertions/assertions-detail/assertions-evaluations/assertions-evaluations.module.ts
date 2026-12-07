import { NgModule } from '@angular/core'
import { CommonModule } from '@angular/common'
import { NzCardModule } from 'ng-zorro-antd/card'
import { NzTableModule } from 'ng-zorro-antd/table'
import { NzTagModule } from 'ng-zorro-antd/tag'
import { NzToolTipModule } from 'ng-zorro-antd/tooltip'
import { NzPopoverModule } from 'ng-zorro-antd/popover'
import { NzSpaceModule } from 'ng-zorro-antd/space';
import { NzTypographyModule } from 'ng-zorro-antd/typography'
import { NzDescriptionsModule } from 'ng-zorro-antd/descriptions'
import { NzGridModule } from 'ng-zorro-antd/grid'
import { NzTabsModule } from 'ng-zorro-antd/tabs'
import { NzIconModule } from 'ng-zorro-antd/icon';
import { NzAlertModule } from 'ng-zorro-antd/alert';
import { CvcEvidenceTagModule } from '@app/components/evidence/evidence-tag/evidence-tag.module'
import { AssertionsEvaluationsPage } from './assertions-evaluations.page'
import { CvcPipesModule } from '@app/core/pipes/pipes.module'
import { CvcSpecificationEvaluationTagModule } from '@app/components/specification-evaluations/specification-evaluation-tag/specification-evaluation-tag.module'
import { CvcAttributeTagModule } from '@app/forms/components/attribute-tag/attribute-tag.module'

@NgModule({
  declarations: [AssertionsEvaluationsPage],
  imports: [
    CommonModule,
    NzCardModule,
    NzTableModule,
    NzTagModule,
    NzToolTipModule,
    NzPopoverModule,
    NzSpaceModule,
    NzTypographyModule,
    NzDescriptionsModule,
    NzGridModule,
    NzTabsModule,
    NzIconModule,
    NzAlertModule,
    CvcEvidenceTagModule,
    CvcPipesModule,
    CvcSpecificationEvaluationTagModule,
    CvcAttributeTagModule,
  ],
  exports: [AssertionsEvaluationsPage],
})
export class AssertionsEvaluationsModule {}
