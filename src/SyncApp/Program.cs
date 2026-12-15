using System.Data;
using Microsoft.Data.SqlClient;
using Npgsql;
using NpgsqlTypes;

// CI sets CRM_CONNECTION_STRING (SQL login on Linux), local runs fall back to Windows login
string CrmConnectionString = Environment.GetEnvironmentVariable("CRM_CONNECTION_STRING") ?? "Server=localhost;Database=SyncCrm;Integrated Security=true;TrustServerCertificate=true";
const string BillingConnectionString = "Host=localhost;Database=billing;Username=postgres";

using SqlConnection crm = new SqlConnection(CrmConnectionString);
using NpgsqlConnection billing = new NpgsqlConnection(BillingConnectionString);
crm.Open();
billing.Open();

CrmToBilling();
BillingToCrm();

void CrmToBilling()
{
    long? since = GetBillingWatermark();
    // billing changes CRM hasn't received yet, needed to spot conflicts
    object billingSince = ToDbValue(GetCrmWatermark());

    long? to = null;
    int afterCustomerID = 0;
    int rows = 0;

    // all pages in one transaction, a crash halfway leaves the watermark where it was
    using NpgsqlTransaction transaction = billing.BeginTransaction();
    while (true)
    {
        (long To, string? Changes, int? LastCustomerID) page;
        try
        {
            page = GetCrmChanges(since, to, afterCustomerID);
        }
        catch (SqlException ex) when (ex.Number == 50001)
        {
            // change tracking history was cleaned up, start over with a full load
            Console.WriteLine("history gone, doing a full load");
            since = null;
            afterCustomerID = 0;
            page = GetCrmChanges(null, null, 0);
        }
        to = page.To;

        using NpgsqlCommand apply = new NpgsqlCommand("SELECT apply_customers(@changes, @to, @billing_since)", billing, transaction);
        apply.Parameters.Add("changes", NpgsqlDbType.Jsonb).Value = ToDbValue(page.Changes);
        apply.Parameters.Add("to", NpgsqlDbType.Bigint).Value = page.To;
        apply.Parameters.Add("billing_since", NpgsqlDbType.Bigint).Value = billingSince;
        rows += Convert.ToInt32(apply.ExecuteScalar());

        // no last ID = that was the last page
        if (page.LastCustomerID.HasValue == false)
        {
            break;
        }
        afterCustomerID = page.LastCustomerID.Value;
    }
    transaction.Commit();

    Console.WriteLine($"crm_to_billing: since {Describe(since)}, to {to}, rows {rows}");
}

void BillingToCrm()
{
    long? since = GetCrmWatermark();

    long to;
    string? changes = null;
    using (NpgsqlCommand read = new NpgsqlCommand("SELECT to_ver, changes::text FROM get_customer_changes(@since)", billing))
    {
        read.Parameters.Add("since", NpgsqlDbType.Bigint).Value = ToDbValue(since);
        using NpgsqlDataReader reader = read.ExecuteReader();
        reader.Read();
        to = reader.GetInt64(0);
        if (reader.IsDBNull(1) == false)
        {
            changes = reader.GetString(1);
        }
    }

    using SqlCommand apply = new SqlCommand("sync.ApplyCustomers", crm);
    apply.CommandType = CommandType.StoredProcedure;
    apply.Parameters.Add("@Changes", SqlDbType.NVarChar, -1).Value = ToDbValue(changes);
    apply.Parameters.Add("@To", SqlDbType.BigInt).Value = to;
    apply.ExecuteNonQuery();

    Console.WriteLine($"billing_to_crm: since {Describe(since)}, to {to}");
}

long? GetBillingWatermark()
{
    using NpgsqlCommand command = new NpgsqlCommand("SELECT get_watermark('crm_to_billing')", billing);
    object? result = command.ExecuteScalar();
    if (result == null || result == DBNull.Value)
    {
        return null;
    }
    return Convert.ToInt64(result);
}

long? GetCrmWatermark()
{
    using SqlCommand command = new SqlCommand("sync.GetWatermark", crm);
    command.CommandType = CommandType.StoredProcedure;
    command.Parameters.Add("@Direction", SqlDbType.NVarChar, 50).Value = "billing_to_crm";
    SqlParameter lastParam = command.Parameters.Add("@LastVersion", SqlDbType.BigInt);
    lastParam.Direction = ParameterDirection.Output;
    command.ExecuteNonQuery();

    if (lastParam.Value == DBNull.Value)
    {
        return null;
    }
    return (long)lastParam.Value;
}

(long To, string? Changes, int? LastCustomerID) GetCrmChanges(long? sinceVersion, long? toVersion, int afterCustomerID)
{
    using SqlCommand command = new SqlCommand("sync.GetCustomerChanges", crm);
    // first page parks every pending change, at 1M rows that takes longer than the 30s default
    command.CommandTimeout = 600;
    command.CommandType = CommandType.StoredProcedure;
    command.Parameters.Add("@Since", SqlDbType.BigInt).Value = ToDbValue(sinceVersion);

    // NULL on the first page, the proc sets it, later pages send it back
    SqlParameter toParam = command.Parameters.Add("@To", SqlDbType.BigInt);
    toParam.Direction = ParameterDirection.InputOutput;
    toParam.Value = ToDbValue(toVersion);

    SqlParameter changesParam = command.Parameters.Add("@Changes", SqlDbType.NVarChar, -1);
    changesParam.Direction = ParameterDirection.Output;

    command.Parameters.Add("@AfterCustomerID", SqlDbType.Int).Value = afterCustomerID;

    SqlParameter lastParam = command.Parameters.Add("@LastCustomerID", SqlDbType.Int);
    lastParam.Direction = ParameterDirection.Output;

    command.ExecuteNonQuery();

    string? changes = null;
    if (changesParam.Value != DBNull.Value)
    {
        changes = (string)changesParam.Value;
    }

    int? lastCustomerID = null;
    if (lastParam.Value != DBNull.Value)
    {
        lastCustomerID = (int)lastParam.Value;
    }
    return ((long)toParam.Value, changes, lastCustomerID);
}

object ToDbValue(object? value)
{
    if (value == null)
    {
        return DBNull.Value;
    }
    return value;
}

string Describe(long? version)
{
    if (version.HasValue)
    {
        return version.Value.ToString();
    }
    return "start";
}