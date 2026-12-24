import { LightningElement, api } from 'lwc';
import { CloseActionScreenEvent } from 'lightning/actions';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import loadPreview from '@salesforce/apex/WDR_PhoneCallController.preview';
import callCustomer from '@salesforce/apex/WDR_PhoneCallController.callCustomer';

/** Case action: shows what the AI will ask, then queues the call. */
export default class WdrCallCustomer extends LightningElement {
    preview;
    question = '';
    error;
    loading = false;
    caseId;

    // a screen action receives the record id after the component is created
    @api
    get recordId() {
        return this.caseId;
    }
    set recordId(value) {
        if (value && value !== this.caseId) {
            this.caseId = value;
            this.load();
        }
    }

    get hasQuestions() {
        return this.preview?.questions?.length > 0;
    }
    get hasCalls() {
        return this.preview?.calls?.length > 0;
    }
    get cannotCall() {
        return this.loading || !this.preview || (!this.hasQuestions && !this.question.trim());
    }

    async load() {
        await this.run(async () => {
            this.preview = await loadPreview({ caseId: this.caseId });
        });
    }

    handleQuestion(event) {
        this.question = event.detail.value ?? '';
    }

    async handleCall() {
        await this.run(async () => {
            const result = await callCustomer({ caseId: this.caseId, question: this.question });
            if (!result.queued) {
                this.error = result.message;
                return;
            }
            this.dispatchEvent(new ShowToastEvent({ title: 'Call queued', message: 'The AI will call the customer shortly.', variant: 'success' }));
            this.close();
        });
    }

    async run(work) {
        this.loading = true;
        this.error = undefined;
        try {
            await work();
        } catch (err) {
            this.error = err?.body?.message ?? 'Something went wrong. Please try again.';
        } finally {
            this.loading = false;
        }
    }

    close() {
        this.dispatchEvent(new CloseActionScreenEvent());
    }
}
