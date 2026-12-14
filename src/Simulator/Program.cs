using Microsoft.Data.SqlClient;
using Npgsql;

const string CrmConnectionString = "Server=localhost;Database=SyncCrm;Integrated Security=true;TrustServerCertificate=true";
const string BillingConnectionString = "Host=localhost;Database=billing;Username=postgres";
const int EditsPerSide = 5;
const int AddressEditsPerSide = 2;
const int NewCustomers = 2;

using SqlConnection crm = new SqlConnection(CrmConnectionString);
using NpgsqlConnection billing = new NpgsqlConnection(BillingConnectionString);
crm.Open();
billing.Open();

// every pick is a different customer, so the only conflicts are the planned ones
int[] ids = GetFreeCustomerIds();
Random.Shared.Shuffle(ids);
int taken = 0;

// normal edits, each side only touches its own fields
int[] crmPhoneIds = Take(EditsPerSide);
foreach (int id in crmPhoneIds)
{
    Crm("UPDATE dbo.Customer SET PhoneNumber = @Value WHERE CustomerID = @ID", id, RandomPhone());
}
Console.WriteLine($"crm phone edits: {string.Join(", ", crmPhoneIds)}");

int[] billingCreditIds = Take(EditsPerSide);
foreach (int id in billingCreditIds)
{
    Billing("UPDATE customer SET credit_limit = @value WHERE customer_id = @id", id, RandomCredit());
}
Console.WriteLine($"billing credit edits: {string.Join(", ", billingCreditIds)}");

// address edits on one side only, no conflict
int[] crmAddressIds = Take(AddressEditsPerSide);
foreach (int id in crmAddressIds)
{
    Crm("UPDATE dbo.Customer SET AddressLine1 = @Value WHERE CustomerID = @ID", id, RandomAddress());
}
Console.WriteLine($"crm address edits: {string.Join(", ", crmAddressIds)}");

int[] billingAddressIds = Take(AddressEditsPerSide);
foreach (int id in billingAddressIds)
{
    Billing("UPDATE customer SET address_line1 = @value WHERE customer_id = @id", id, RandomAddress());
}
Console.WriteLine($"billing address edits: {string.Join(", ", billingAddressIds)}");

// only CRM creates customers
for (int i = 0; i < NewCustomers; i++)
{
    Console.WriteLine($"crm new customer: {CrmNewCustomer()}");
}

int[] crmDeleteIds = Take(1);
Crm("DELETE FROM dbo.Customer WHERE CustomerID = @ID", crmDeleteIds[0]);
Console.WriteLine($"crm delete: {crmDeleteIds[0]}");

// planned conflicts
int[] conflictIds = Take(3);

Crm("UPDATE dbo.Customer SET AddressLine1 = @Value WHERE CustomerID = @ID", conflictIds[0], "CRM side " + RandomAddress());
Billing("UPDATE customer SET address_line1 = @value WHERE customer_id = @id", conflictIds[0], "Billing side " + RandomAddress());
Console.WriteLine($"conflict address: {conflictIds[0]}");

Crm("DELETE FROM dbo.Customer WHERE CustomerID = @ID", conflictIds[1]);
Billing("UPDATE customer SET credit_limit = @value WHERE customer_id = @id", conflictIds[1], RandomCredit());
Console.WriteLine($"conflict crm delete + billing edit: {conflictIds[1]}");

Crm("UPDATE dbo.Customer SET PhoneNumber = @Value WHERE CustomerID = @ID", conflictIds[2], RandomPhone());
Billing("DELETE FROM customer WHERE customer_id = @id", conflictIds[2]);
Console.WriteLine($"conflict crm edit + billing delete: {conflictIds[2]}");

int[] GetFreeCustomerIds()
{
    // customers held by an open conflict are left alone
    const string sql = """
        WITH open_conflict AS (
        	SELECT
        		customer_id
        	FROM
        		sync_conflict
        	WHERE
        		resolved_at IS NULL
        )
        SELECT
        	customer.customer_id
        FROM
        	customer
        LEFT JOIN
        	open_conflict ON open_conflict.customer_id = customer.customer_id
        WHERE
        	open_conflict.customer_id IS NULL
        """;

    using NpgsqlCommand command = new NpgsqlCommand(sql, billing);
    using NpgsqlDataReader reader = command.ExecuteReader();
    List<int> result = new List<int>();
    while (reader.Read())
    {
        result.Add(reader.GetInt32(0));
    }
    return result.ToArray();
}

int[] Take(int count)
{
    if (taken + count > ids.Length)
    {
        throw new InvalidOperationException("not enough free customers left");
    }
    int[] picked = ids[taken..(taken + count)];
    taken += count;
    return picked;
}

int CrmNewCustomer()
{
    const string sql = """
        INSERT INTO dbo.Customer (
        	CustomerID
          , CustomerName
          , PhoneNumber
          , WebsiteURL
          , AddressLine1
          , AddressLine2
          , PostalCode
          , CreditLimit
          , IsOnCreditHold
          , PaymentDays
        )
        OUTPUT
        	inserted.CustomerID
        SELECT
        	MAX(CustomerID) + 1
          , N'Sim Customer ' + CAST(MAX(CustomerID) + 1 AS nvarchar(10))
          , @Phone
          , N'http://www.example.com'
          , @Address
          , NULL
          , N'90000'
          , NULL
          , 0
          , 7
        FROM
        	dbo.Customer
        """;

    using SqlCommand command = new SqlCommand(sql, crm);
    command.Parameters.AddWithValue("@Phone", RandomPhone());
    command.Parameters.AddWithValue("@Address", RandomAddress());
    return Convert.ToInt32(command.ExecuteScalar());
}

void Crm(string sql, int id, object? value = null)
{
    using SqlCommand command = new SqlCommand(sql, crm);
    command.Parameters.AddWithValue("@ID", id);
    if (value != null)
    {
        command.Parameters.AddWithValue("@Value", value);
    }
    command.ExecuteNonQuery();
}

void Billing(string sql, int id, object? value = null)
{
    using NpgsqlCommand command = new NpgsqlCommand(sql, billing);
    command.Parameters.AddWithValue("id", id);
    if (value != null)
    {
        command.Parameters.AddWithValue("value", value);
    }
    command.ExecuteNonQuery();
}

string RandomPhone()
{
    return $"(555) {Random.Shared.Next(100, 1000)}-{Random.Shared.Next(1000, 10000)}";
}

string RandomAddress()
{
    return $"{Random.Shared.Next(1, 1000)} Sim Street";
}

decimal RandomCredit()
{
    return Random.Shared.Next(2, 41) * 500m;
}