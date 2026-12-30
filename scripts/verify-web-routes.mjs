import fs from 'node:fs';
import path from 'node:path';

// Review inventory for the Next.js App Router. This checks route coverage and
// Swift entry points only. Changes to behavior within a page need separate tests.
const destinations = {
  accounting: 'accounting',
  'accounting/cash': 'cashAccounts',
  'accounting/checks': 'checks',
  'accounting/eod': 'eod',
  'accounting/fet': 'fet',
  'accounting/fet/ledger': 'fetLedger',
  'accounting/fet/sources': 'fetSources',
  'accounting/monthly-sales': 'monthlySales',
  'accounting/periods': 'accountingPeriods',
  'accounting/payment-accounts': 'paymentAccounts',
  'accounting/warehouse-accounts': 'warehouseAccounts',
  'accounting/stripe-clearing': 'stripeClearing',
  'accounting/warehouse-performance': 'warehousePerformance',
  activity: 'activity',
  'api-keys': 'apiKeys',
  approvals: 'approvals',
  'customer-relations': 'customerRelations',
  customers: 'customers',
  'customers/analytics': 'customerAnalytics',
  dashboard: 'dashboard',
  employees: 'employees',
  'employees/commissions': 'commissions',
  inventory: 'inventory',
  'inventory/adjustments': 'stockAdjustments',
  'inventory/counts': 'inventoryCounts',
  'inventory/sku-management': 'skuManagement',
  'inventory/storefront': 'storefrontManage',
  'inventory/storefront/settings': 'storefrontSettings',
  'inventory/storefront/visitors': 'storefrontVisitors',
  'inventory/transfers': 'transfers',
  money: 'money',
  notifications: 'notifications',
  orders: 'orders',
  'orders/inquiries': 'retailInquiries',
  purchasing: 'purchasing',
  'purchasing/replenishment': 'replenishment',
  returns: 'returns',
  roles: 'roles',
  sales: 'sales',
  'sales/new': 'newQuote',
  settings: 'shopSettings',
  'settings/brand-info': 'brandInfo',
  'settings/contact-us': 'contactDirectory',
  'settings/tax-data': 'taxData',
  'settings/tire-attributes': 'tireAttributes',
  'settings/warehouses': 'warehouses',
  suppliers: 'suppliers',
  tiers: 'tiers',
  users: 'users',
  vendors: 'vendors',
  'work-orders': 'workOrders',
};

const screens = {
  '': 'RootGateView',
  'accounting/accounts/[code]/history': 'AccountHistorySheet',
  'customers/[id]': 'CustomerDetailNativeView',
  'customers/analytics/[id]': 'CustomerAnalyticsDetailNativeView',
  'employees/[id]': 'EmployeeDetailNativeView',
  'employees/[id]/commission-payout': 'CommissionPayoutSheet',
  'employees/[id]/payouts/[payoutId]': 'CommissionPayoutDetailSheet',
  'inventory/adjust': 'StockAdjustBatchNativeView',
  'inventory/counts/[id]': 'InventoryCountDetailNativeView',
  'inventory/counts/[id]/sheet': 'InventoryCountPrintButton',
  'inventory/counts/new': 'NewInventoryCountNativeView',
  'inventory/skus/[id]/history': 'SkuHistoryNativeView',
  'inventory/transfers/[id]': 'StockTransferDetailNativeView',
  'inventory/transfers/new': 'NewStockTransferNativeView',
  login: 'LoginView',
  'm/upload': 'PhoneUploadView',
  'orders/[id]': 'OrderDetailNativeView',
  'payment-applications/[id]': 'PaymentApplicationDetailNativeView',
  'payment-applications/new': 'PaymentApplicationEditorNativeView',
  profile: 'AccountSettingsView',
  'purchasing/containers/[id]': 'ContainerDetailNativeView',
  'purchasing/orders/[id]': 'PurchaseOrderDetailNativeView',
  'purchasing/replenishment/configuration': 'PlanningSettingsScreen',
  'purchasing/replenishment/runs/[id]': 'PlanningRunScreen',
  'sales/[id]': 'SaleDetailNativeView',
  'sales/[id]/edit': 'EditSaleNativeView',
  'suppliers/[id]': 'SupplierDetailNativeView',
  'vendors/[id]': 'VendorDetailNativeView',
};

const links = ['privacy', 'support'];
const app = process.argv[2] && path.resolve(process.argv[2], 'app');
if (!app || !fs.existsSync(app)) {
  console.error('Usage: node scripts/verify-web-routes.mjs /path/to/tire-shop/apps/web');
  process.exit(2);
}

const pages = new Set(fs.readdirSync(app, { recursive: true })
  .filter(file => /^page\.(?:tsx?|jsx?|mdx)$/.test(path.basename(file)))
  .map(file => file.split(path.sep).slice(0, -1).join('/')));
const mapped = new Set([...Object.keys(destinations), ...Object.keys(screens), ...links]);
const ios = path.resolve(import.meta.dirname, '..', 'TireShop');
const read = file => fs.readFileSync(path.join(ios, file), 'utf8');
const swift = fs.readdirSync(ios).filter(file => file.endsWith('.swift')).map(read).join('\n');
const root = read('RootViews.swift');
const registry = read('Destinations.swift');
const errors = [];
for (const page of pages) if (!mapped.has(page)) errors.push(`Review new page /${page}`);
for (const page of mapped) if (!pages.has(page)) errors.push(`Review removed page /${page}`);
for (const [page, key] of Object.entries(destinations)) {
  if (!registry.includes(`Destination(key: "${key}"`) || !root.includes(`case "${key}":`)) {
    errors.push(`Missing destination ${key} for /${page}`);
  }
}
for (const [page, name] of Object.entries(screens)) {
  if (!swift.includes(`struct ${name}:`) || !(swift.includes(`${name}(`) || swift.includes(`${name} {`))) {
    errors.push(`Missing SwiftUI entry point ${name} for /${page}`);
  }
}
for (const page of links) {
  if (!root.includes(`https://laolin.net/${page}`)) errors.push(`Missing profile link for /${page}`);
}
if (errors.length) {
  console.error(errors.join('\n'));
  process.exitCode = 1;
} else {
  console.log(`Matched ${pages.size} web pages to ${Object.keys(destinations).length} menu destinations, ${Object.keys(screens).length} other entry points and ${links.length} links.`);
}
