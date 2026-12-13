##! The failures a campaign command reports: invalid input exits 2, a failed operation exits 1.

## A campaign failure: invalid input, a failed operation, or a usage error.
export error CampaignError = Invalid | Operation | Usage
